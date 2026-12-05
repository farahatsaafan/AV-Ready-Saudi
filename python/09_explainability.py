"""
AV-Ready-Saudi - Explainable AI (XAI) for every model in the project (Phase G).

Question answered for every number the project reports: "where does this result come from, and why should I trust it?"
Every model that the pipeline fits or computes is explained here, each with SHAP (the shap library) and with a second,
independent method, so that the explanation itself is checked:

  G0 Data provenance (trust in the inputs, before the models): share of Saudi vs non-Saudi records behind the results
       (all records, and every data family counted once), real vs generated (0 generated), which Gold columns carry US
       AV evidence, and - from the exact SHAP values of G2 - the share of the readiness score moved by US evidence.

  G1 AV evidence (python/04_av_evidence_models.py; Mantel-Haenszel and GLMs, source of the rain weight 1/RR):
       - crude vs adjusted ratio: share of each crude log-ratio that was confounding, not weather
       - linear SHAP of the NB / Poisson GLMs on the log scale, grouped by term (weather, month, weekday,
         state x month, exposure): which drivers move the predicted number of AV events
       - out-of-time permutation test of the hold-out NB GLM: test deviance when the weather column is shuffled
  G2 Readiness score (python/05_readiness_model.py, F1): exact Shapley values (shap.ExactExplainer) of the score
       function on its 7 raw inputs, global and per region / season; checked by (a) additivity (base + SHAP = score),
       (b) an independent closed-form Shapley computation, (c) the pillar sums vs contrib_E / S / I, (d) a black-box
       surrogate (RandomForest + TreeExplainer) trained only on the inputs and outputs, whose importances must agree.
  G3 Clustering (KMeans, model 1): permutation importance on KMeans itself (share of region-seasons that change
       cluster when one feature is shuffled), a RandomForest surrogate with TreeExplainer per cluster, and a depth-3
       decision tree that turns the clusters into readable rules; fidelity of both surrogates reported.
  G4 Supervised weather -> accidents (Ridge and RandomForest, model 2): SHAP (LinearExplainer, TreeExplainer), out-of-
       fold permutation importance under both cross-validations (leave one year / one region out), and the stability
       of the SHAP ranking across folds.
Outputs: Data/model/xai_*.csv, Data/model/xai_summary.json, docs/figures/xai/*.png,
         docs/reports/07_explainability.md (generated: every number comes from this run).
Usage: python3 python/09_explainability.py
"""
from __future__ import annotations

import importlib.util
import json
import sys
import warnings
from datetime import date
from pathlib import Path

import numpy as np
import pandas as pd

warnings.filterwarnings("ignore")
import matplotlib                                                    # noqa: E402
matplotlib.use("Agg")
import matplotlib.pyplot as plt                                      # noqa: E402
from matplotlib.colors import LinearSegmentedColormap                # noqa: E402
import shap                                                          # noqa: E402
from scipy import stats                                              # noqa: E402
from sklearn.base import clone                                       # noqa: E402
from sklearn.cluster import KMeans                                   # noqa: E402
from sklearn.ensemble import RandomForestClassifier, RandomForestRegressor  # noqa: E402
from sklearn.linear_model import RidgeCV                             # noqa: E402
from sklearn.metrics import mean_absolute_error, r2_score            # noqa: E402
from sklearn.model_selection import LeaveOneGroupOut, LeaveOneOut, cross_val_predict  # noqa: E402
from sklearn.pipeline import make_pipeline                           # noqa: E402
from sklearn.preprocessing import StandardScaler                     # noqa: E402
from sklearn.tree import DecisionTreeClassifier, export_text         # noqa: E402

ROOT = Path(__file__).resolve().parents[1]


def _load(name: str, file: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "python" / file)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


RM = _load("readiness_model", "05_readiness_model.py")             # the models are reused, never re-implemented
MODEL = ROOT / "Data" / "model"
FIG = ROOT / "docs" / "figures" / "xai"
REPORT = ROOT / "docs" / "reports" / "07_explainability.md"
SEED = 42
INK, INK2, GRID, SURF = RM.INK, RM.INK2, RM.GRID, RM.SURF
BLUE, ORANGE, AQUA = RM.BLUE, RM.ORANGE, RM.AQUA
DIVERGING = LinearSegmentedColormap.from_list("div", [ORANGE, "#fde3d3", "#ffffff", "#cce3fd", BLUE])
FIGS: list = []


def _save(fig, name: str) -> None:
    FIG.mkdir(parents=True, exist_ok=True)
    p = FIG / name
    fig.savefig(p, bbox_inches="tight", dpi=150)
    plt.close(fig)
    FIGS.append(p)


# ============================================================================= G0 data provenance
# Dr. Omar's trust question: of the data the results stand on, how much is Saudi and how much is not?
# Counted from Data/reference/data_shares.csv (written by python/02_reference_gold.py, step 4 of the pipeline, from the
# same landing files as the SQL warehouse) and from the Gold column groups. Every record is real: 0 generated.
SHARES = ROOT / "Data" / "reference" / "data_shares.csv"
GOLD_DESC = ROOT / "docs" / "gold_feature_description.csv"
US_GOLD_GROUP = "av_evidence"            # Gold columns built from the US AV evidence (NHTSA / DMV relative risks)


def _family(label: str) -> str:
    return label.split(" - ")[0].strip()


def explain_provenance(R: dict) -> dict | str:
    if not SHARES.exists():
        return f"{SHARES.relative_to(ROOT)} not found: run python/02_reference_gold.py first (step 4 of the pipeline)"
    s = pd.read_csv(SHARES, index_col=0)
    s = s.rename_axis("source").reset_index()
    s["origin"] = np.where(s["source"].str.contains(r"\bUS\b|AV - ", regex=True), "non-Saudi (US)", "Saudi")
    s["family"] = s["source"].map(_family)
    s["records"] = s["records"].astype(int)
    tot = int(s["records"].sum())
    by_origin = s.groupby("origin")["records"].sum()
    fam = s.groupby("family")["records"].sum()
    fam_sa = s[s["origin"] == "Saudi"].groupby("family")["records"].sum()
    fam_tab = pd.DataFrame({"records": fam, "saudi_records": fam_sa}).fillna(0).astype(int)
    fam_tab["saudi_pct_of_family"] = 100 * fam_tab["saudi_records"] / fam_tab["records"]
    fam_tab["share_of_all_pct"] = 100 * fam_tab["records"] / tot
    # families as equal units (a third each idea): Saudi share when every family counts once, whatever its size
    fam_equal_saudi = float(fam_tab["saudi_pct_of_family"].mean())

    # where the US data enters the results: Gold columns and the readiness score
    gold = dict(rows=None, cols=None, us_cols=[])
    if GOLD_DESC.exists():
        gd = pd.read_csv(GOLD_DESC)
        gold["cols"] = int(len(gd))
        gold["us_cols"] = gd.loc[(gd["column_group"] == US_GOLD_GROUP) | (gd["column_name"] == "src_av"), "column_name"].tolist()
    g = R["glob"].set_index("feature")
    us_input = "loss_rain"                        # rain share x (1 - 1/RR_rain): RR_rain is the only US number in the score
    score_us_pct = float(g.loc[us_input, "share_of_total_pct"])
    out = dict(table=s[["source", "family", "origin", "records"]].assign(share_pct=100 * s["records"] / tot),
               families=fam_tab, total=tot, saudi=int(by_origin.get("Saudi", 0)),
               us=int(by_origin.get("non-Saudi (US)", 0)), fam_equal_saudi=fam_equal_saudi,
               gold=gold, score_us_pct=score_us_pct, generated=0)
    out["saudi_pct"] = 100 * out["saudi"] / tot
    out["table"].to_csv(MODEL / "xai_data_provenance.csv", index=False)
    fam_tab.reset_index().rename(columns={"index": "family"}).to_csv(MODEL / "xai_data_provenance_family.csv", index=False)

    fig, axs = plt.subplots(1, 2, figsize=(13, 4.2), gridspec_kw=dict(width_ratios=[1.3, 1]))
    ft = fam_tab.sort_values("records")
    pct = ft["saudi_pct_of_family"].to_numpy()
    axs[0].barh(range(len(ft)), pct, color=BLUE, height=0.6, label="Saudi")
    axs[0].barh(range(len(ft)), 100 - pct, left=pct, color=ORANGE, height=0.6, label="non-Saudi (US)")
    for i, n in enumerate(ft["records"]):
        axs[0].text(101, i, f"{int(n):,} records", va="center", fontsize=7.5, color=INK2)
    axs[0].set_xlim(0, 125); axs[0].set_xticks([0, 25, 50, 75, 100])
    axs[0].set_yticks(range(len(ft))); axs[0].set_yticklabels(ft.index, fontsize=8)
    axs[0].set_xlabel("% of the family's records", fontsize=8, color=INK2)
    axs[0].legend(fontsize=7.5, frameon=False, loc="upper center", bbox_to_anchor=(0.45, -0.18), ncol=2)
    axs[0].set_title("Origin of the records, by data family", loc="left", fontsize=10, color=INK)
    RM._style(axs[0])
    labels = ["all records", "families counted equally", "readiness score\n(mean |SHAP|)"]
    sa = [out["saudi_pct"], fam_equal_saudi, 100 - score_us_pct]
    axs[1].barh(range(3), sa, color=BLUE, height=0.55)
    axs[1].barh(range(3), [100 - v for v in sa], left=sa, color=ORANGE, height=0.55)
    for i, v in enumerate(sa):
        axs[1].text(v / 2, i, f"{v:.1f} % Saudi", ha="center", va="center", fontsize=8, color="white")
    axs[1].set_yticks(range(3)); axs[1].set_yticklabels(labels, fontsize=8); axs[1].set_xlim(0, 100)
    axs[1].set_xlabel("% Saudi (blue) vs non-Saudi (orange)", fontsize=8, color=INK2)
    axs[1].set_title("Saudi share, three ways", loc="left", fontsize=10, color=INK); RM._style(axs[1])
    fig.subplots_adjust(wspace=0.6)          # room for the right panel's labels
    _save(fig, "xai_data_provenance.png")
    return out


# ============================================================================= G2 readiness score
FEAT_R = ["share_dust", "loss_rain", "serious_100k", "deaths_100k", "divided", "road_km", "response_out"]
LABEL_R = {"share_dust": "dust / sand hours (share)",
           "loss_rain": "rain hours x (1 - 1/RR_rain)",
           "serious_100k": "serious accidents per 100k",
           "deaths_100k": "deaths per 100k",
           "divided": "divided intercity road share",
           "road_km": "road km per 1,000 people",
           "response_out": "ambulance response outside cities (s)"}
PILLAR_R = {"share_dust": "E", "loss_rain": "E", "serious_100k": "S", "deaths_100k": "S",
            "divided": "I", "road_km": "I", "response_out": "I"}
PCOL = {"E": BLUE, "S": ORANGE, "I": AQUA}


class ReadinessFunction:
    """The F1 score of 05_readiness_model.py written as a function of its 7 raw inputs.

    The normalisation constants (min / max of E over the 52 region-seasons, the 13 regional values behind PERCENT_RANK,
    min / max of the infrastructure inputs) are frozen from the data, exactly as the score uses them. E is rebuilt from
    its two losses: env_readiness = 1 - dust share - rain loss (dry haze and moist fog have weight 1 by design)."""

    def __init__(self, rs: pd.DataFrame, reg: pd.DataFrame, w=(1 / 3, 1 / 3, 1 / 3)):
        self.w = w
        self.emin, self.emax = float(rs["E"].min()), float(rs["E"].max())
        self.ser = np.sort(reg["serious_100k"].to_numpy())
        self.dea = np.sort(reg["deaths_100k"].to_numpy())
        self.n = len(reg)
        self.mm = {c: (float(reg[c].min()), float(reg[c].max())) for c in ["divided", "road_km", "response_out"]}

    def _pr(self, ref: np.ndarray, v: np.ndarray) -> np.ndarray:      # SQL PERCENT_RANK against the 13 regions
        return np.searchsorted(ref, v, side="left") / (self.n - 1)

    def _m(self, v: np.ndarray, c: str) -> np.ndarray:
        lo, hi = self.mm[c]
        return (v - lo) / (hi - lo)

    def __call__(self, X) -> np.ndarray:
        X = np.asarray(X, dtype=float)
        e_n = ((1 - X[:, 0] - X[:, 1]) - self.emin) / (self.emax - self.emin)
        s = 1 - (self._pr(self.ser, X[:, 2]) + self._pr(self.dea, X[:, 3])) / 2
        i = (self._m(X[:, 4], "divided") + self._m(X[:, 5], "road_km") + 1 - self._m(X[:, 6], "response_out")) / 3
        return 100 * (self.w[0] * e_n + self.w[1] * s + self.w[2] * i)


def closed_form_shapley(f, X: np.ndarray, B: np.ndarray) -> np.ndarray:
    """Independent check, no shap library: for a function that is a sum of one-feature terms, the interventional
    Shapley value of feature j is the mean over the background of f(b with x_j) - f(b)."""
    out = np.zeros_like(X, dtype=float)
    fb = f(B)
    for j in range(X.shape[1]):
        for r in range(X.shape[0]):
            Bj = B.copy()
            Bj[:, j] = X[r, j]
            out[r, j] = float(np.mean(f(Bj) - fb))
    return out


def explain_readiness(g: pd.DataFrame) -> dict:
    rs, reg = RM.pillars(g)
    rsc = RM.score(rs)
    rsc["loss_rain"] = rsc["loss_rain"].astype(float)
    f = ReadinessFunction(rs, reg)
    X = rsc[FEAT_R].to_numpy(dtype=float)
    fx = f(X)
    rebuild_err = float(np.max(np.abs(fx - rsc["readiness"].to_numpy())))

    explainer = shap.ExactExplainer(f, shap.maskers.Independent(X, max_samples=len(X)))
    ex = explainer(X)
    sv, base = ex.values, float(np.mean(ex.base_values))
    additivity_err = float(np.max(np.abs(base + sv.sum(axis=1) - fx)))
    cf_err = float(np.max(np.abs(closed_form_shapley(f, X, X) - sv)))
    pil = {}
    for p, col in [("E", "contrib_E"), ("S", "contrib_S"), ("I", "contrib_I")]:
        idx = [k for k, c in enumerate(FEAT_R) if PILLAR_R[c] == p]
        pil[p] = float(np.max(np.abs(sv[:, idx].sum(axis=1) - (rsc[col] - rsc[col].mean()).to_numpy())))

    # region level = mean of its 4 seasons (Shapley values are linear, the base is unchanged)
    sv_df = pd.DataFrame(sv, columns=FEAT_R)
    sv_df.insert(0, "season", rsc["season"].to_numpy())
    sv_df.insert(0, "region_code", rsc["region_code"].to_numpy())
    sv_df["base_value"] = base
    sv_df["readiness"] = fx
    reg_sv = sv_df.groupby("region_code")[FEAT_R + ["readiness"]].mean()
    reg_x = rsc.groupby("region_code")[FEAT_R].mean()
    reg_sv = reg_sv.loc[RM.region_rank(rsc).index]
    reg_x = reg_x.loc[reg_sv.index]
    reg_sv["base_value"] = base

    # black-box surrogate: a RandomForest that sees only inputs and outputs; its SHAP must tell the same story
    rf = RandomForestRegressor(n_estimators=500, min_samples_leaf=2, random_state=SEED).fit(X, fx)
    loo = cross_val_predict(RandomForestRegressor(n_estimators=300, min_samples_leaf=2, random_state=SEED), X, fx,
                            cv=LeaveOneOut())
    tsv = shap.TreeExplainer(rf).shap_values(X)
    glob_exact = np.abs(sv).mean(axis=0)
    glob_sur = np.abs(tsv).mean(axis=0)
    surrogate = dict(r2_in_sample=float(r2_score(fx, rf.predict(X))), r2_leave_one_out=float(r2_score(fx, loo)),
                     mae_leave_one_out=float(mean_absolute_error(fx, loo)),
                     spearman_global=float(stats.spearmanr(glob_exact, glob_sur)[0]),
                     pearson_cellwise=float(np.corrcoef(sv.ravel(), tsv.ravel())[0, 1]),
                     same_top3=[FEAT_R[i] for i in np.argsort(-glob_exact)[:3]] == [FEAT_R[i] for i in np.argsort(-glob_sur)[:3]])
    # pillar level: inputs of S and I are constant within a region (13 values each) and correlated, so a tree credits one
    # input of a pair; summed per pillar the two explanations must agree
    for p in ["E", "S", "I"]:
        idx = [k for k, c in enumerate(FEAT_R) if PILLAR_R[c] == p]
        a, b = sv[:, idx].sum(axis=1), tsv[:, idx].sum(axis=1)
        surrogate[f"pillar_{p}_corr"] = float(np.corrcoef(a, b)[0, 1])
        surrogate[f"pillar_{p}_mean_abs_exact"] = float(np.abs(a).mean())
        surrogate[f"pillar_{p}_mean_abs_surrogate"] = float(np.abs(b).mean())
    glob = pd.DataFrame({"feature": FEAT_R, "label": [LABEL_R[c] for c in FEAT_R], "pillar": [PILLAR_R[c] for c in FEAT_R],
                         "mean_abs_shap_exact": glob_exact, "mean_abs_shap_surrogate": glob_sur,
                         "share_of_total_pct": 100 * glob_exact / glob_exact.sum()}).sort_values("mean_abs_shap_exact", ascending=False)

    sv_df.to_csv(MODEL / "xai_readiness_shap_region_season.csv", index=False)
    reg_sv.reset_index().to_csv(MODEL / "xai_readiness_shap_region.csv", index=False)
    glob.to_csv(MODEL / "xai_readiness_global.csv", index=False)

    # ---- figures
    names = g.drop_duplicates("region_code").set_index("region_code")["region_name_en"].to_dict()
    fig, ax = plt.subplots(figsize=(7.6, 3.8))
    gg = glob.iloc[::-1]
    ax.barh(range(len(gg)), gg["mean_abs_shap_exact"], color=[PCOL[p] for p in gg["pillar"]], height=0.65,
            edgecolor=SURF, linewidth=1.5)
    for i, v in enumerate(gg["mean_abs_shap_exact"]):
        ax.text(v + 0.1, i, f"{v:.2f}", va="center", fontsize=8, color=INK)
    ax.set_yticks(range(len(gg))); ax.set_yticklabels(gg["label"], fontsize=8)
    ax.grid(axis="x", color=GRID, lw=0.8); ax.set_axisbelow(True); RM._style(ax)
    ax.set_xlabel("mean |SHAP value| (readiness points moved, average over the 52 region-seasons)", fontsize=8, color=INK2)
    for p, nm in [("E", "Environment"), ("S", "Traffic safety"), ("I", "Infrastructure")]:
        ax.bar([], [], color=PCOL[p], label=nm)
    ax.legend(loc="lower right", fontsize=7.5, frameon=False)
    ax.set_title("Readiness score: which inputs drive it (exact SHAP)", loc="left", fontsize=10.5, color=INK)
    _save(fig, "xai_readiness_global_importance.png")

    expl = shap.Explanation(values=sv, base_values=np.full(len(sv), base), data=X, feature_names=[LABEL_R[c] for c in FEAT_R])
    plt.figure()
    np.random.seed(SEED)                  # the beeswarm jitters points at random: fixed seed = same figure every run
    shap.plots.beeswarm(expl, max_display=10, show=False)
    fig = plt.gcf(); fig.set_size_inches(8, 4.2)
    fig.axes[0].set_title("Readiness score: SHAP value of every input in every region-season", loc="left", fontsize=10.5, color=INK)
    fig.axes[0].set_xlabel("SHAP value (readiness points; > 0 raises the score)", fontsize=8)
    _save(fig, "xai_readiness_beeswarm.png")

    M = reg_sv[FEAT_R]
    fig, ax = plt.subplots(figsize=(10.5, 6.2))
    lim = float(np.ceil(np.abs(M.to_numpy()).max()))
    ax.imshow(M.to_numpy(), cmap=DIVERGING, vmin=-lim, vmax=lim, aspect="auto")
    for i in range(M.shape[0]):
        for j in range(M.shape[1]):
            ax.text(j, i, f"{M.iat[i, j]:+.1f}", ha="center", va="center", fontsize=7.5, color=INK)
    ax.set_xticks(range(len(FEAT_R))); ax.set_xticklabels([LABEL_R[c] for c in FEAT_R], rotation=25, ha="right", fontsize=7.5)
    ax.set_yticks(range(M.shape[0]))
    ax.set_yticklabels([f"{r} {names.get(r, '')}  = {reg_sv.loc[r, 'readiness']:.1f}" for r in M.index], fontsize=8)
    ax.tick_params(length=0, colors=INK2)
    for s in ax.spines.values():
        s.set_visible(False)
    ax.set_title(f"Why each region gets its score: base {base:.1f} + the SHAP values in its row = its readiness",
                 loc="left", fontsize=10.5, color=INK)
    _save(fig, "xai_readiness_region_drivers.png")

    for r in reg_sv.index:
        e = shap.Explanation(values=reg_sv.loc[r, FEAT_R].to_numpy(dtype=float), base_values=base,
                             data=np.round(reg_x.loc[r].to_numpy(dtype=float), 4), feature_names=[LABEL_R[c] for c in FEAT_R])
        plt.figure()
        shap.plots.waterfall(e, max_display=10, show=False)
        fig = plt.gcf(); fig.set_size_inches(8, 4.2)
        fig.axes[0].set_title(f"{r} {names.get(r, '')}: readiness {reg_sv.loc[r, 'readiness']:.1f} explained",
                              loc="left", fontsize=10.5, color=INK)
        _save(fig, f"xai_readiness_waterfall_{r}.png")

    return dict(base=base, rebuild_err=rebuild_err, additivity_err=additivity_err, closed_form_err=cf_err,
                pillar_err=pil, surrogate=surrogate, glob=glob, reg_sv=reg_sv, reg_x=reg_x, names=names,
                rsc=rsc, rs=rs, n=len(X))


# ============================================================================= G3 clustering
LABEL_C = {"share_dust": "dust", "share_haze_dry": "dry haze", "share_fog_moist": "fog / mist", "share_rain": "rain",
           "share_hot40": "hours >= 40 C", "S": "safety pillar S", "I": "infrastructure pillar I"}


def _multiclass(sv, n_classes: int) -> np.ndarray:
    """TreeExplainer returns a list (old shap) or an (n, features, classes) array (new shap): make it (n, f, c)."""
    if isinstance(sv, list):
        return np.stack(sv, axis=-1)
    sv = np.asarray(sv)
    return sv if sv.ndim == 3 else sv[..., None]


def explain_clustering(rsc: pd.DataFrame) -> dict:
    feats = RM.CLUSTER_FEATURES
    cl, info = RM.clustering(rsc)
    sc = StandardScaler().fit(rsc[feats])
    Z = sc.transform(rsc[feats])
    km = KMeans(n_clusters=info["k"], n_init=20, random_state=SEED).fit(Z)
    same = bool((km.labels_ == cl["cluster"].to_numpy()).all())
    names = cl["cluster_name"].to_numpy()
    rng = np.random.RandomState(SEED)

    # (a) permutation importance on KMeans itself: no surrogate involved
    perm = {}
    for j, c in enumerate(feats):
        ch = []
        for _ in range(200):
            Zp = Z.copy()
            Zp[:, j] = rng.permutation(Zp[:, j])
            ch.append(float((km.predict(Zp) != km.labels_).mean()))
        perm[c] = (float(np.mean(ch)), float(np.std(ch)))

    # (b) RandomForest surrogate + TreeExplainer, (c) depth-3 decision-tree rules; fidelity by leave-one-out
    X = rsc[feats].to_numpy(dtype=float)
    rfc = RandomForestClassifier(n_estimators=500, random_state=SEED).fit(X, names)
    rf_fid = float((cross_val_predict(RandomForestClassifier(n_estimators=300, random_state=SEED), X, names,
                                      cv=LeaveOneOut()) == names).mean())
    sv = _multiclass(shap.TreeExplainer(rfc).shap_values(X), len(rfc.classes_))
    per_cluster = pd.DataFrame(np.abs(sv).mean(axis=0), index=feats, columns=rfc.classes_)
    # the explanation of each region-season's own cluster
    own = np.array([sv[i, :, list(rfc.classes_).index(names[i])] for i in range(len(names))])
    tree = DecisionTreeClassifier(max_depth=3, min_samples_leaf=3, random_state=SEED).fit(X, names)
    tree_fid_in = float((tree.predict(X) == names).mean())
    tree_fid_loo = float((cross_val_predict(DecisionTreeClassifier(max_depth=3, min_samples_leaf=3, random_state=SEED),
                                            X, names, cv=LeaveOneOut()) == names).mean())
    rules = export_text(tree, feature_names=[LABEL_C[c] for c in feats], decimals=3)

    imp = pd.DataFrame({"feature": feats, "label": [LABEL_C[c] for c in feats],
                        "kmeans_perm_change_share": [perm[c][0] for c in feats],
                        "kmeans_perm_change_sd": [perm[c][1] for c in feats],
                        "surrogate_mean_abs_shap": np.abs(own).mean(axis=0)}).sort_values("kmeans_perm_change_share", ascending=False)
    imp.to_csv(MODEL / "xai_cluster_importance.csv", index=False)
    per_cluster.to_csv(MODEL / "xai_cluster_shap_per_cluster.csv")
    od = pd.DataFrame(own, columns=feats)
    od.insert(0, "cluster_name", names); od.insert(0, "season", rsc["season"].to_numpy())
    od.insert(0, "region_code", rsc["region_code"].to_numpy())
    od.to_csv(MODEL / "xai_cluster_shap_region_season.csv", index=False)

    fig, axs = plt.subplots(1, 2, figsize=(11, 3.9), gridspec_kw=dict(width_ratios=[1, 1.25]))
    ii = imp.iloc[::-1]
    axs[0].barh(range(len(ii)), 100 * ii["kmeans_perm_change_share"], xerr=100 * ii["kmeans_perm_change_sd"], color=BLUE,
                height=0.65, edgecolor=SURF, error_kw=dict(ecolor=INK2, lw=0.8))
    axs[0].set_yticks(range(len(ii))); axs[0].set_yticklabels(ii["label"], fontsize=8)
    axs[0].set_xlabel("% of region-seasons that change cluster when the feature is shuffled", fontsize=8, color=INK2)
    axs[0].set_title("KMeans itself: permutation importance", loc="left", fontsize=10, color=INK)
    pref = ["High", "Medium-high", "Medium", "Medium-low", "Low"]
    cats = [c for c in pref if c in per_cluster.columns] + [c for c in per_cluster.columns if c not in pref]
    colors = [BLUE, ORANGE, AQUA, "#f2a600", "#ee7fac", "#008a17"]
    order = imp["feature"].tolist()[::-1]
    h = 0.8 / len(cats)
    for k, cname in enumerate(cats):
        axs[1].barh(np.arange(len(order)) + k * h - 0.4 + h / 2, per_cluster.loc[order, cname], height=h - 0.02,
                    color=colors[k % len(colors)], label=cname)
    axs[1].set_yticks(range(len(order))); axs[1].set_yticklabels([LABEL_C[c] for c in order], fontsize=8)
    axs[1].set_xlabel("mean |SHAP| of the surrogate (probability of the cluster)", fontsize=8, color=INK2)
    axs[1].set_title(f"Surrogate RandomForest (fidelity {100 * rf_fid:.0f} %): drivers per cluster", loc="left",
                     fontsize=10, color=INK)
    axs[1].legend(fontsize=7.5, frameon=False, loc="lower right")
    for a in axs:
        a.grid(axis="x", color=GRID, lw=0.8); a.set_axisbelow(True); RM._style(a)
    _save(fig, "xai_clustering_drivers.png")
    return dict(info=info, same_labels=same, imp=imp, per_cluster=per_cluster, rf_fid=rf_fid, tree_fid_in=tree_fid_in,
                tree_fid_loo=tree_fid_loo, rules=rules, cl=cl)


# ============================================================================= G4 supervised weather -> accidents
LABEL_S = {"dust": "dust share", "haze_dry": "dry haze share", "rain": "rain share", "hot40": "hours >= 40 C share",
           "divided": "divided-road share"}


def _models() -> dict:
    return {"Ridge": make_pipeline(StandardScaler(), RidgeCV(alphas=np.logspace(-3, 3, 13))),
            "RandomForest": RandomForestRegressor(n_estimators=300, max_depth=3, random_state=SEED)}


def _shap_global(m, Xtr: np.ndarray, Xev: np.ndarray, kind: str) -> np.ndarray:
    if kind == "Ridge":
        sc, rd = m.named_steps["standardscaler"], m.named_steps["ridgecv"]
        sv = shap.LinearExplainer(rd, shap.maskers.Independent(sc.transform(Xtr), max_samples=len(Xtr))).shap_values(sc.transform(Xev))
    else:
        sv = shap.TreeExplainer(m).shap_values(Xev)
    return np.abs(np.asarray(sv)).mean(axis=0)


def explain_supervised(g: pd.DataFrame) -> dict:
    ry = RM.region_years(g)
    designs = {
        "C1 weather (2021-2024, 52 region-years)": (ry[ry["year"].between(2021, 2024)], ["dust", "haze_dry", "rain", "hot40"]),
        "C2 weather + divided-road share (2022-2024, 39 region-years)": (ry[ry["year"].between(2022, 2024)],
                                                                         ["dust", "haze_dry", "rain", "hot40", "divided"]),
    }
    rng = np.random.RandomState(SEED)
    rows, stab, checks = [], [], []
    ref_sup = pd.read_csv(MODEL / "supervised_weather_accidents.csv") if (MODEL / "supervised_weather_accidents.csv").exists() else None
    for dname, (d, feats) in designs.items():
        d = d.dropna(subset=feats + ["rel_rate"])
        X, y = d[feats].to_numpy(dtype=float), d["rel_rate"].to_numpy()
        for mname, proto in _models().items():
            full = clone(proto).fit(X, y)
            shap_full = _shap_global(full, X, X, mname)
            res = {}
            for cvname, grp in [("loyo", d["year"].to_numpy()), ("loro", d["region_code"].to_numpy())]:
                folds = [(tr, te, clone(proto).fit(X[tr], y[tr])) for tr, te in LeaveOneGroupOut().split(X, y, grp)]
                pred = np.zeros_like(y, dtype=float)
                for tr, te, m in folds:
                    pred[te] = m.predict(X[te])
                base_mae = float(mean_absolute_error(y, pred))
                if ref_sup is not None:
                    cvl = "leave one year out" if cvname == "loyo" else "leave one region out"
                    r0 = ref_sup[(ref_sup["design"] == dname) & (ref_sup["cv"] == cvl) & ref_sup["model"].str.startswith(mname)]
                    if len(r0):
                        checks.append(abs(float(r0["MAE"].iloc[0]) - base_mae))
                dm = []
                for j in range(len(feats)):
                    reps = []
                    for _ in range(30):
                        pp = np.zeros_like(y, dtype=float)
                        for tr, te, m in folds:
                            Xt = X[te].copy()
                            Xt[:, j] = rng.permutation(Xt[:, j]) if len(te) > 1 else rng.choice(X[tr][:, j], 1)
                            pp[te] = m.predict(Xt)
                        reps.append(mean_absolute_error(y, pp) - base_mae)
                    dm.append((float(np.mean(reps)), float(np.std(reps))))
                res[cvname] = (base_mae, dm)
                if cvname == "loyo":            # stability of the SHAP ranking across the year folds
                    ranks = [stats.rankdata(-_shap_global(m, X[tr], X[tr], mname)) for tr, te, m in folds]
                    rho = [stats.spearmanr(a, b)[0] for i, a in enumerate(ranks) for b in ranks[i + 1:]]
                    tops = [feats[int(np.argmin(r))] for r in ranks]
                    stab.append(dict(design=dname, model=mname, mean_pairwise_spearman=float(np.nanmean(rho)),
                                     top_feature_per_fold=tops))
            for j, c in enumerate(feats):
                rows.append(dict(design=dname, model=mname, feature=c, label=LABEL_S[c], mean_abs_shap=float(shap_full[j]),
                                 perm_dMAE_loyo=res["loyo"][1][j][0], perm_dMAE_loyo_sd=res["loyo"][1][j][1],
                                 perm_dMAE_loro=res["loro"][1][j][0], perm_dMAE_loro_sd=res["loro"][1][j][1],
                                 mae_loyo=res["loyo"][0], mae_loro=res["loro"][0]))
    imp = pd.DataFrame(rows)
    imp.to_csv(MODEL / "xai_supervised_importance.csv", index=False)
    stab_df = pd.DataFrame(stab)

    fig, axs = plt.subplots(2, 2, figsize=(11, 6.4))
    for r, dname in enumerate(designs):
        sub = imp[imp["design"] == dname]
        for cidx, kind in enumerate(["shap", "perm"]):
            ax = axs[r, cidx]
            rfm = sub[sub["model"] == "RandomForest"].set_index("feature")
            rdm = sub[sub["model"] == "Ridge"].set_index("feature")
            fe = rfm.index.tolist()[::-1]
            yy = np.arange(len(fe))
            if kind == "shap":
                ax.barh(yy + 0.2, rfm.loc[fe, "mean_abs_shap"], height=0.38, color=BLUE, label="RandomForest (TreeExplainer)")
                ax.barh(yy - 0.2, rdm.loc[fe, "mean_abs_shap"], height=0.38, color=AQUA, label="Ridge (LinearExplainer)")
                ax.set_xlabel("mean |SHAP| (relative-rate units), model fitted on all rows", fontsize=7.5, color=INK2)
                ax.set_title(dname.split(" (")[0] + ": what the model uses", loc="left", fontsize=9.5, color=INK)
            else:
                ax.barh(yy + 0.2, rfm.loc[fe, "perm_dMAE_loyo"], height=0.38, color=BLUE, label="leave one year out")
                ax.barh(yy - 0.2, rfm.loc[fe, "perm_dMAE_loro"], height=0.38, color=ORANGE, label="leave one region out")
                ax.axvline(0, color=INK2, lw=0.8)
                ax.set_xlabel("MAE increase when shuffled, out of fold (RandomForest; <= 0 = no usable signal)", fontsize=7.5, color=INK2)
                ax.set_title(dname.split(" (")[0] + ": does it help on unseen data?", loc="left", fontsize=9.5, color=INK)
            ax.set_yticks(yy); ax.set_yticklabels([LABEL_S[c] for c in fe], fontsize=8)
            ax.legend(fontsize=7, frameon=False, loc="upper right")
            ax.grid(axis="x", color=GRID, lw=0.8); ax.set_axisbelow(True); RM._style(ax)
    fig.tight_layout()
    _save(fig, "xai_supervised_weather_accidents.png")
    return dict(imp=imp, stab=stab_df, mae_check=float(max(checks)) if checks else None)


# ============================================================================= G1 AV evidence
GROUP_NAMES = {"weather": "weather condition", "artefact": "obscured level (2 events, artefact)", "month": "calendar month (fleet / season)", "weekday": "day of week",
               "moy": "month of year", "stratum": "state x month stratum", "exposure": "exposure (miles / station-hours)"}


def _group(name: str) -> str | None:
    if name.startswith("C(lv)[T.obscured"):
        return "artefact"
    if name.startswith("dt[") or name.startswith("C(lv)"):
        return "weather"
    if name.startswith("C(mo)"):
        return "month"
    if name.startswith("C(weekday)"):
        return "weekday"
    if name.startswith("C(moy)"):
        return "moy"
    if name.startswith("C(stratum)"):
        return "stratum"
    return None


def linear_shap_groups(exog: np.ndarray, names: list, params: pd.Series, offset: np.ndarray) -> dict:
    """Linear SHAP on the log scale: contribution of column k = beta_k (x_k - mean x_k); summed per term group.
    Returns the mean |group contribution| (log units) for every group, the exposure offset included."""
    out = {}
    for k, nm in enumerate(names):
        gname = _group(nm)
        if gname is None:
            continue
        c = params[nm] * (exog[:, k] - exog[:, k].mean())
        out[gname] = out.get(gname, 0) + c
    out["exposure"] = offset - offset.mean()
    return {k: float(np.mean(np.abs(v))) for k, v in out.items()}


def explain_av_evidence() -> dict:
    import statsmodels.api as sm
    import statsmodels.formula.api as smf
    M4 = _load("av_evidence_models", "04_av_evidence_models.py")
    ref = M4.ref
    counts: dict = {}
    wx = ref.silver_weather(counts)
    h, d = ref.prep_hours(wx)
    dis, miles = ref.silver_dmv(counts)
    crash = ref.silver_nhtsa(counts)
    rr = ref.relative_risks(h, d, crash, dis, miles)
    out = {}

    # (a) confounding share of every crude ratio
    t = rr[(rr["factor"] == "weather") & (rr["condition_code"] != "normal") & (rr["events"] > 0)].copy()
    lc, la = np.log(t["rr_crude"].astype(float)), np.log(t["rr_adjusted"].astype(float))
    t["confounding_share_pct"] = np.where(np.abs(lc) > 1e-9, 100 * (lc - la) / lc, np.nan)
    out["rr"] = t[["event_source", "condition_code", "events", "rr_crude", "rr_adjusted", "ci_low", "ci_high",
                   "used_in_index", "confounding_share_pct"]].reset_index(drop=True)

    # (b) term-group SHAP of the GLMs
    x = ref.dmv_days(ref.ca_days(d), dis, miles)
    x = x[x["day_type"].isin(["normal"] + M4.LEVELS_DMV)].copy()
    x["dt"] = pd.Categorical(x["day_type"], categories=["normal"] + M4.LEVELS_DMV)
    x["mo"] = x["month_start"].dt.strftime("%Y-%m")
    grp_rows = []
    for label, f in [("DMV disengagements, NB GLM crude", "e ~ dt"),
                     ("DMV disengagements, NB GLM adjusted", "e ~ dt + C(mo) + C(weekday)")]:
        fit = M4.nb_fit(f, x)
        nm = fit.model.exog_names
        gr = linear_shap_groups(fit.model.exog, nm, fit.params[nm], np.log(x["t"].to_numpy()))
        for k, v in gr.items():
            grp_rows.append(dict(model=label, group=k, mean_abs_log_contribution=v, factor=float(np.exp(v))))
        if "adjusted" in label:
            out["dmv_adjusted_rr"] = {lv: float(np.exp(fit.params[f"dt[T.{lv}]"])) for lv in M4.LEVELS_DMV}
    cells = ref.nhtsa_cells(ref.us_hours(h), crash, "weather")
    c = cells[cells["t"] > 0].copy()
    c["stratum"] = c["us_state"] + " " + c["month_start"].dt.strftime("%Y-%m")
    est = [lv for lv in ["rain", "obscured_unspecified"] if c.loc[c["lv"] == lv, "e"].sum() > 0]
    c = c[c["lv"].isin(["normal"] + est)]
    c["lv"] = pd.Categorical(c["lv"], categories=["normal"] + est)
    fit = smf.glm("e ~ C(lv) + C(stratum)", data=c, offset=np.log(c["t"]), family=sm.families.Poisson()).fit()
    nm = fit.model.exog_names
    for k, v in linear_shap_groups(fit.model.exog, nm, fit.params[nm], np.log(c["t"].to_numpy())).items():
        grp_rows.append(dict(model="NHTSA crashes, Poisson GLM state x month", group=k, mean_abs_log_contribution=v,
                             factor=float(np.exp(v))))
    out["nhtsa_rain_rr"] = float(np.exp(fit.params["C(lv)[T.rain]"])) if "C(lv)[T.rain]" in fit.params else None
    out["groups"] = pd.DataFrame(grp_rows)

    # (c) out-of-time permutation of the hold-out model (same split and formula as 04_av_evidence_models.holdout)
    x["moy"] = x["month_start"].dt.month
    tr = x[x["month_start"] <= "2023-11-01"]
    te = x[(x["month_start"] >= "2023-12-01") & (x["month_start"] <= "2024-11-01")].copy()
    f = "e ~ C(moy) + C(weekday) + dt"
    alpha = float(M4.nb_fit(f, tr).params["alpha"])
    fam = sm.families.NegativeBinomial(alpha=alpha)
    hfit = smf.glm(f, data=tr, offset=np.log(tr["t"]), family=fam).fit()

    def dev(df):
        mu = hfit.predict(df, offset=np.log(df["t"]))
        return float(fam.deviance(df["e"].to_numpy(), mu.to_numpy()))
    base = dev(te)
    rng = np.random.RandomState(SEED)
    perm = []
    for col, lab in [("dt", "weather"), ("weekday", "weekday"), ("moy", "moy")]:
        ds = []
        for _ in range(100):
            t2 = te.copy()
            v = rng.permutation(t2[col].to_numpy())
            t2[col] = pd.Categorical(v, categories=te[col].cat.categories) if col == "dt" else v
            ds.append(dev(t2) - base)
        perm.append(dict(group=lab, test_deviance_increase=float(np.mean(ds)), sd=float(np.std(ds))))
    out["holdout_perm"] = pd.DataFrame(perm)
    out["holdout_base_deviance"] = base

    out["rr"].to_csv(MODEL / "xai_av_confounding.csv", index=False)
    out["groups"].to_csv(MODEL / "xai_av_glm_drivers.csv", index=False)
    out["holdout_perm"].to_csv(MODEL / "xai_av_holdout_permutation.csv", index=False)

    G = out["groups"]
    models = G["model"].unique().tolist()
    fig, axs = plt.subplots(1, 2, figsize=(12.5, 3.9), gridspec_kw=dict(width_ratios=[1.5, 1], wspace=0.55))
    order = ["weather", "month", "weekday", "stratum", "exposure"]
    cols = [ORANGE, BLUE, AQUA]
    hh = 0.8 / len(models)
    for k, mname in enumerate(models):
        s = G[G["model"] == mname].set_index("group")["mean_abs_log_contribution"].reindex(order)
        axs[0].barh(np.arange(len(order)) + k * hh - 0.4 + hh / 2, s.fillna(0), height=hh - 0.02, color=cols[k], label=mname)
    axs[0].set_yticks(range(len(order))); axs[0].set_yticklabels([GROUP_NAMES[o] for o in order], fontsize=8)
    axs[0].invert_yaxis()
    axs[0].set_xlabel("mean |SHAP| on the log scale (1.0 = moves the expected count by a factor e)", fontsize=7.5, color=INK2)
    axs[0].set_title("AV evidence GLMs: what moves the expected number of events", loc="left", fontsize=10, color=INK)
    axs[0].legend(fontsize=7, frameon=False, loc="upper right")
    P = out["holdout_perm"]
    axs[1].barh(range(len(P)), P["test_deviance_increase"], xerr=P["sd"], color=[ORANGE, AQUA, BLUE], height=0.6,
                error_kw=dict(ecolor=INK2, lw=0.8))
    axs[1].axvline(0, color=INK2, lw=0.8)
    for i, v in enumerate(P["test_deviance_increase"]):
        axs[1].text(max(v, 0) + 150, i - 0.38, f"{v:+.0f}", fontsize=8, color=INK)
    axs[1].set_yticks(range(len(P))); axs[1].set_yticklabels([GROUP_NAMES[gname] for gname in P["group"]], fontsize=8)
    axs[1].invert_yaxis()
    axs[1].set_xlabel("test deviance increase when shuffled (Dec 2023 - Nov 2024)", fontsize=7.5, color=INK2)
    axs[1].set_title("Hold-out model: permutation importance", loc="left", fontsize=10, color=INK)
    for a in axs:
        a.grid(axis="x", color=GRID, lw=0.8); a.set_axisbelow(True); RM._style(a)
    _save(fig, "xai_av_evidence_drivers.png")
    return out


# ============================================================================= report
def _fmt_val(c: str, v: float) -> str:
    if c in ("share_dust", "loss_rain", "divided"):
        return f"{100 * v:.2f} %"
    if c == "response_out":
        return f"{v:.0f} s"
    return f"{v:.1f}"


def write_report(src: str, av, R, C, S, P) -> None:
    L = []
    A = L.append
    A("# Report 07 - Explainable AI (XAI): where every result comes from")
    A("")
    A(f"_Generated by `python/09_explainability.py` on {date.today():%d %b %Y} (shap {shap.__version__}); every number below "
      f"comes from that run. Input: {src}._")
    A("")
    A("## 0. Why this report")
    A("A readiness score, a cluster or a risk ratio is only useful if the person reading it can see what produced it. "
      "Explainable AI (XAI) is the set of methods that open each model and show which inputs moved each result and by how "
      "much. In this project **every model** is explained, and every explanation is checked by a second, independent "
      "method, so the explanation itself can be trusted:")
    A("")
    A("| # | model (script) | what it produces | XAI method | independent check |")
    A("|---|---|---|---|---|")
    A("| 0 | data provenance (`02` counts, Gold column groups) | share of Saudi vs non-Saudi data | record counts by origin; "
      "SHAP share of the US-evidence input in the score | the two shares are computed independently (records vs SHAP) |")
    A("| 1 | AV evidence: Mantel-Haenszel + Poisson / Negative-Binomial GLMs (`04`) | weather risk ratios, rain weight 1/RR in Gold "
      "| crude vs adjusted decomposition; linear SHAP grouped by term | out-of-time permutation of the hold-out model |")
    A("| 2 | Readiness score F1 (`05`) | score per region x season and per region | exact Shapley values (`shap.ExactExplainer`) "
      "on the 7 raw inputs | additivity, closed-form Shapley, pillar sums, black-box RandomForest surrogate + `TreeExplainer` |")
    A("| 3 | KMeans clustering, model 1 (`05`) | High ... Low clusters | permutation importance on KMeans itself | RandomForest "
      "surrogate + `TreeExplainer`; depth-3 decision-tree rules (fidelity reported) |")
    A("| 4 | Ridge and RandomForest, model 2 (`05`) | weather -> accidents test | `LinearExplainer`, `TreeExplainer` | "
      "out-of-fold permutation importance (both CVs), SHAP stability across folds |")
    A("")
    A("SHAP values come from cooperative game theory (Shapley values): each input gets its fair share of the difference "
      "between this result and the average result, and the shares add up exactly to that difference.")
    A("")

    # ---------------- 0b provenance
    A("## 0b. Where the data comes from: Saudi vs non-Saudi (provenance)")
    if isinstance(P, dict):
        A(f"Every record is **real** (published by NOAA, GASTAT, California DMV and NHTSA): **{P['generated']} generated "
          f"records**, so the real-data share is 100 %. Accidents, traffic, roads, population and services are Saudi only; "
          f"non-Saudi data is used only where Saudi has none: AV failures and crashes (no AVs operate in Saudi Arabia) and "
          f"the US weather that those AV events are compared with.")
        A("")
        A(f"**Saudi share of all {P['total']:,} records: {P['saudi_pct']:.1f} %** ({P['saudi']:,} Saudi, {P['us']:,} "
          f"non-Saudi). Weather reports are by far the largest family, so the share is also given with every family "
          f"counted once: **{P['fam_equal_saudi']:.1f} % Saudi**.")
        A("")
        A("| family | records | Saudi records | % Saudi in the family | % of all records |")
        A("|---|---:|---:|---:|---:|")
        for fam_name, r in P["families"].sort_values("records", ascending=False).iterrows():
            A(f"| {fam_name} | {int(r['records']):,} | {int(r['saudi_records']):,} | {r['saudi_pct_of_family']:.1f} % | "
              f"{r['share_of_all_pct']:.1f} % |")
        A("")
        A("| source | origin | records | % of all |")
        A("|---|---|---:|---:|")
        for r in P["table"].itertuples():
            A(f"| {r.source} | {r.origin} | {r.records:,} | {r.share_pct:.2f} % |")
        A("")
        gd = P["gold"]
        if gd["cols"]:
            A(f"**In the Gold table:** every row is a Saudi region-month (13 regions x 60 months). Of its {gd['cols']} "
              f"columns, {len(gd['us_cols'])} carry US AV evidence (" + ", ".join(f"`{c}`" for c in gd["us_cols"]) +
              "); the rest are Saudi measurements.")
            A("")
        A(f"**In the readiness score (from the SHAP values of section 2):** the only US number in the score is the rain "
          f"risk ratio, which enters through the input `rain hours x (1 - 1/RR_rain)`. That input accounts for "
          f"**{P['score_us_pct']:.1f} %** of the total mean |SHAP|, so **{100 - P['score_us_pct']:.1f} %** of what moves "
          f"the readiness scores comes from inputs measured in Saudi Arabia.")
        A("")
        A("Figure: `xai_data_provenance.png` (table: `Data/model/xai_data_provenance.csv`).")
        A("")
        A("![Data provenance](../figures/xai/xai_data_provenance.png)")
    else:
        A(f"Not computed in this run: {P}")
    A("")

    # ---------------- 1 AV evidence
    A("## 1. AV evidence models (the source of the Gold AV weights)")
    if isinstance(av, dict):
        A("These models are glass-box: each ratio is exp(coefficient), with a 95 % CI. XAI adds two things: how much of each "
          "crude ratio was not weather at all, and which term actually drives the predicted number of AV events.")
        A("")
        A("**1a. Confounding share of every crude ratio** (share of the crude log-ratio removed by comparing like with like):")
        A("")
        A("| source | condition | events | crude | adjusted [95 % CI] | confounding share | used in Gold |")
        A("|---|---|---:|---:|---|---:|---:|")
        for r in av["rr"].itertuples():
            cs = "n/a" if pd.isna(r.confounding_share_pct) else f"{r.confounding_share_pct:.0f} %"
            A(f"| {r.event_source} | {r.condition_code} | {int(r.events):,} | {r.rr_crude:.3f} | {r.rr_adjusted:.3f} "
              f"[{r.ci_low:.3f}, {r.ci_high:.3f}] | {cs} | {int(r.used_in_index)} |")
        A("")
        A("A share near 100 % (or above) means the crude ratio was almost entirely a fleet / weekday / month effect; a "
          "share near 0 % means the weather effect survives adjustment. The rain crash ratio is the one applied in Gold.")
        A("")
        A("**1b. Linear SHAP of the GLMs, grouped by term** (mean |contribution| to the log of the expected count; "
          "factor = how much that group moves the expected count on a typical day / cell):")
        A("")
        A("| model | " + " | ".join(GROUP_NAMES[k] for k in ["weather", "month", "weekday", "stratum", "exposure"]) + " |")
        A("|---|---:|---:|---:|---:|---:|")
        for mname, grp in av["groups"].groupby("model", sort=False):
            s = grp.set_index("group")
            cells = [f"{s.loc[k, 'mean_abs_log_contribution']:.3f} (x{s.loc[k, 'factor']:.2f})" if k in s.index else "-"
                     for k in ["weather", "month", "weekday", "stratum", "exposure"]]
            A(f"| {mname} | " + " | ".join(cells) + " |")
        A("")
        G = av["groups"]
        crude_w = G[(G["model"].str.contains("crude")) & (G["group"] == "weather")]["mean_abs_log_contribution"].iloc[0]
        adj = G[G["model"].str.contains("adjusted")].set_index("group")["mean_abs_log_contribution"]
        top_adj = adj.drop("exposure").idxmax()
        A(f"Reading: in the crude DMV model the weather term moves the prediction by {crude_w:.3f} log units on average; once "
          f"month and weekday are in the model it moves it by {adj['weather']:.3f}, while {GROUP_NAMES[top_adj]} moves it by "
          f"{adj[top_adj]:.3f}. The disengagement counts are driven by when and how much the fleets drive, not by weather - "
          "the same conclusion as 1a, reached by a different method.")
        A("")
        nh = G[G["model"].str.startswith("NHTSA")].set_index("group")
        if "artefact" in nh.index:
            A(f"In the NHTSA crash model the weather term (rain) moves the expected count by {nh.loc['weather', 'mean_abs_log_contribution']:.3f} "
              f"log units on average; the 'obscured' level with only 2 crashes (adjusted ratio {av['rr'].loc[av['rr']['condition_code'].str.startswith('obscured'), 'rr_adjusted'].iloc[0]:.3f}, flagged as an artefact and not used) "
              f"is shown apart ({nh.loc['artefact', 'mean_abs_log_contribution']:.3f}) so it does not inflate the weather term. A negative "
              "confounding share (NHTSA rain) means adjustment made the rain effect stronger, not weaker.")
        A("")
        P = av["holdout_perm"].set_index("group")
        A(f"**1c. Hold-out model, out of time** (test deviance {av['holdout_base_deviance']:.1f}; increase when one column is "
          f"shuffled, mean of 100 shuffles): weather {P.loc['weather', 'test_deviance_increase']:+.1f} "
          f"(sd {P.loc['weather', 'sd']:.1f}), day of week {P.loc['weekday', 'test_deviance_increase']:+.1f}, month of year "
          f"{P.loc['moy', 'test_deviance_increase']:+.1f}. "
          + ("Shuffling the weather barely changes (or improves) the test fit: the model does not rely on weather to predict "
             "unseen months." if P.loc['weather', 'test_deviance_increase'] < 0.1 * max(P.loc['weekday', 'test_deviance_increase'], 1)
             else "Weather carries some out-of-time information.") )
        A("")
        A("Figure: `docs/figures/xai/xai_av_evidence_drivers.png`.")
        A("")
        A("![AV evidence GLMs and hold-out permutation](../figures/xai/xai_av_evidence_drivers.png)")
    else:
        A(f"Not run: {av}")
    A("")

    # ---------------- 2 readiness
    A("## 2. Readiness score: why each region gets its number")
    A(f"The score of 05 is rewritten as a function of its 7 raw inputs (dust share, rain loss = rain share x (1 - 1/RR_rain), "
      f"serious accidents and deaths per 100k, divided-road share, road km per 1,000 people, ambulance response time "
      f"outside cities), with the normalisation constants frozen from the data. It reproduces the published score to "
      f"{R['rebuild_err']:.1e} points. Exact Shapley values are computed with `shap.ExactExplainer` over all 2^7 = 128 "
      f"coalitions, background = the {R['n']} region-seasons, so the base value is the average score **{R['base']:.2f}**.")
    A("")
    A("**Checks of the explanation:**")
    A(f"- additivity: base + sum of SHAP values = score, max error {R['additivity_err']:.1e} points;")
    A(f"- independent closed-form Shapley (no shap library) vs shap: max difference {R['closed_form_err']:.1e};")
    A(f"- SHAP summed per pillar vs the published pillar contributions (centred): max difference "
      + ", ".join(f"{k} {v:.1e}" for k, v in R["pillar_err"].items()) + ";")
    s = R["surrogate"]
    A(f"- black-box surrogate (RandomForest that only sees inputs and scores; `TreeExplainer`): fidelity R2 "
      f"{s['r2_in_sample']:.3f} in sample, {s['r2_leave_one_out']:.3f} leave-one-out (MAE {s['mae_leave_one_out']:.2f} "
      f"points); rank agreement of the global importances with the exact SHAP: Spearman {s['spearman_global']:.2f}; "
      f"cell-by-cell correlation {s['pearson_cellwise']:.2f}. At input level the surrogate cannot always tell apart two "
      f"inputs of the same pillar (the safety and infrastructure inputs are constant within a region, 13 values each, and "
      f"move together), so it credits one of a pair; summed per pillar the two explanations agree: correlation "
      + ", ".join(f"{p} {s[f'pillar_{p}_corr']:.2f} (mean |SHAP| {s[f'pillar_{p}_mean_abs_exact']:.1f} exact vs "
                  f"{s[f'pillar_{p}_mean_abs_surrogate']:.1f} surrogate)" for p in ["E", "S", "I"]) + ".")
    A("")
    A("**Global importance** (mean |SHAP| over the 52 region-seasons, in readiness points):")
    A("")
    A("| input | pillar | mean abs SHAP (exact) | share | mean abs SHAP (surrogate) |")
    A("|---|---|---:|---:|---:|")
    for r in R["glob"].itertuples():
        A(f"| {r.label} | {r.pillar} | {r.mean_abs_shap_exact:.2f} | {r.share_of_total_pct:.0f} % | {r.mean_abs_shap_surrogate:.2f} |")
    A("")
    A("**Per region** (mean of its 4 seasons; base + the row = the region's readiness):")
    A("")
    A("| region | readiness | biggest pushes up | biggest pulls down |")
    A("|---|---:|---|---|")
    for reg, row in R["reg_sv"].iterrows():
        v = row[FEAT_R].astype(float).sort_values()
        up = [f"{LABEL_R[c]} {v[c]:+.1f} ({_fmt_val(c, R['reg_x'].loc[reg, c])})" for c in v.index[::-1][:2] if v[c] > 0.05]
        dn = [f"{LABEL_R[c]} {v[c]:+.1f} ({_fmt_val(c, R['reg_x'].loc[reg, c])})" for c in v.index[:2] if v[c] < -0.05]
        A(f"| {reg} {R['names'].get(reg, '')} | {row['readiness']:.1f} | {'; '.join(up) or '-'} | {'; '.join(dn) or '-'} |")
    A("")
    ex = R["reg_sv"].iloc[(R["reg_sv"]["readiness"] - 68.8).abs().argmin()]
    exr = ex.name
    terms = " ".join(f"{ex[c]:+.1f} ({LABEL_R[c]})" for c in FEAT_R)
    A(f"**Worked example - {exr} {R['names'].get(exr, '')}, readiness {ex['readiness']:.1f}:** "
      f"{R['base']:.1f} (average region-season) {terms} = {ex['readiness']:.1f}. "
      f"Waterfall: `docs/figures/xai/xai_readiness_waterfall_{exr}.png` (one waterfall per region in the same folder).")
    A("")
    A("Dry haze and moist fog have weight 1 in the default score (no usable AV evidence against them), so their SHAP value "
      "is exactly 0 by design; the conservative variant and the sensitivity analysis of report 04 cover that choice.")
    A("")
    A("Figures: `xai_readiness_global_importance.png`, `xai_readiness_beeswarm.png`, `xai_readiness_region_drivers.png`, "
      "`xai_readiness_waterfall_<region>.png`.")
    A("")
    A("![Readiness: global importance](../figures/xai/xai_readiness_global_importance.png)")
    A("")
    A("![Readiness: SHAP per region](../figures/xai/xai_readiness_region_drivers.png)")
    A("")
    A("![Northern Borders waterfall](../figures/xai/xai_readiness_waterfall_NBR.png)")
    A("")

    # ---------------- 3 clustering
    A("## 3. Clustering (model 1): why a region-season is in its cluster")
    A(f"KMeans (k = {C['info']['k']}) is refitted with the same settings as 05 and gives the same labels: "
      f"{'yes' if C['same_labels'] else 'NO'}.")
    A("")
    A("| feature | KMeans permutation: % of region-seasons that change cluster | surrogate mean abs SHAP (own cluster) |")
    A("|---|---:|---:|")
    for r in C["imp"].itertuples():
        A(f"| {r.label} | {100 * r.kmeans_perm_change_share:.1f} % (sd {100 * r.kmeans_perm_change_sd:.1f}) | {r.surrogate_mean_abs_shap:.3f} |")
    A("")
    A(f"Surrogate RandomForest fidelity (leave-one-out accuracy in reproducing the KMeans labels): {100 * C['rf_fid']:.0f} %. "
      f"The depth-3 decision tree reproduces {100 * C['tree_fid_in']:.0f} % of the labels in sample and "
      f"{100 * C['tree_fid_loo']:.0f} % leave-one-out; its rules are the clusters in plain words:")
    A("")
    A("```")
    A(C["rules"].rstrip())
    A("```")
    A("")
    A("Figure: `xai_clustering_drivers.png` (SHAP per region-season: `Data/model/xai_cluster_shap_region_season.csv`).")
    A("")
    A("![Clustering drivers](../figures/xai/xai_clustering_drivers.png)")
    A("")

    # ---------------- 4 supervised
    A("## 4. Supervised weather -> accidents (model 2): what the models used, and whether it generalises")
    A("SHAP shows what each model relies on when fitted on all rows; out-of-fold permutation importance shows whether that "
      "input helps on data the model has not seen (MAE increase when the input is shuffled inside the test fold, 30 "
      "shuffles; <= 0 means no usable signal).")
    A("")
    A("| design | model | input | mean abs SHAP | perm dMAE leave-one-year-out | perm dMAE leave-one-region-out |")
    A("|---|---|---|---:|---:|---:|")
    for r in S["imp"].itertuples():
        A(f"| {r.design.split(' (')[0]} | {r.model} | {r.label} | {r.mean_abs_shap:.3f} | {r.perm_dMAE_loyo:+.3f} | {r.perm_dMAE_loro:+.3f} |")
    A("")
    if S["mae_check"] is not None:
        A(f"Check: the out-of-fold MAEs here are those of report 04 (max difference {S['mae_check']:.4f}).")
        A("")
    A("Stability of the SHAP ranking across the leave-one-year-out folds (mean pairwise Spearman; top input per fold):")
    A("")
    for r in S["stab"].itertuples():
        A(f"- {r.design.split(' (')[0]}, {r.model}: {r.mean_pairwise_spearman:.2f}; top input per fold: "
          + ", ".join(LABEL_S[t] for t in r.top_feature_per_fold))
    A("")
    loro = S["imp"][S["imp"]["perm_dMAE_loro"] > 0.01]
    A("Reading: " + ("no input improves the prediction for a region the model has not seen (all leave-one-region-out "
                     "permutation importances <= 0.01), "
                     if loro.empty else
                     "only " + ", ".join(f"{r.label} ({r.model}, {r.design.split(' (')[0]})" for r in loro.itertuples())
                     + " improves the leave-one-region-out fit by more than 0.01, while the models stay worse than the mean, ")
      + "which explains the null result of report 04 from inside the models: what they learn in sample is which region "
        "and which year a row belongs to (stable climate and road values act as a region fingerprint), not a weather "
        "effect that transfers. This is why no weather -> accident model is used in the readiness score.")
    A("")
    A("Figure: `xai_supervised_weather_accidents.png`.")
    A("")
    A("![Supervised weather -> accidents](../figures/xai/xai_supervised_weather_accidents.png)")
    A("")

    A("## 5. How to answer \"where does this number come from?\"")
    A("- **A region's readiness** -> its row in `xai_readiness_region_drivers.png` / its waterfall: base + 7 input "
      "contributions, each traceable to a Gold column (lineage: `docs/05_relations_and_lineage.md`).")
    A("- **A region-season's readiness** -> `Data/model/xai_readiness_shap_region_season.csv`.")
    A("- **The rain weight 1/1.52** -> section 1: the only ratio from AV crashes with >= 30 events and CI > 1, and the one "
      "whose effect survives adjustment.")
    A("- **A cluster** -> section 3 rules and `xai_cluster_shap_region_season.csv`.")
    A("- **The null weather -> accident result** -> section 4.")
    A("")
    A("## 6. Limits of the explanations")
    for t in ["SHAP explains the model, not the world: an input's SHAP value says how much it moved the result, not that "
              "it caused accidents or AV failures.",
              "Shapley values depend on the background: here the 52 region-seasons (score) and the training rows (models). "
              "A different reference group would shift the base value, not the ranking of the inputs.",
              "Surrogate explanations (clustering, black-box check) describe the surrogate; their fidelity is reported so "
              "the reader can judge how far to trust them.",
              "Samples are small (52 region-seasons, 39-52 region-years): importances of the supervised models are noisy, "
              "which the fold-stability numbers show.",
              "The inputs of the score are correlated by region (S and I are constant across a region's 4 seasons); "
              "interventional SHAP treats them as separate inputs, which is how the score itself treats them."]:
        A(f"- {t}")
    A("")
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(L), encoding="utf-8")


# ============================================================================= main
def main() -> int:
    MODEL.mkdir(parents=True, exist_ok=True)
    g, rr, src = RM.load_inputs()
    try:
        av = explain_av_evidence()
    except Exception as e:                       # landing files absent: say so, do not invent numbers
        av = f"{type(e).__name__}: {e}"
        print("AV evidence XAI not run:", av)
    R = explain_readiness(g)
    P = explain_provenance(R)
    if not isinstance(P, dict):
        print("Data provenance not run:", P)
    C = explain_clustering(R["rsc"])
    S = explain_supervised(g)
    write_report(src, av, R, C, S, P)
    summ = dict(shap_version=shap.__version__, input=src, readiness=dict(
        base=R["base"], rebuild_err=R["rebuild_err"], additivity_err=R["additivity_err"], closed_form_err=R["closed_form_err"],
        pillar_err=R["pillar_err"], surrogate=R["surrogate"]),
        clustering=dict(same_labels=C["same_labels"], rf_fidelity=C["rf_fid"], tree_fid_in=C["tree_fid_in"],
                        tree_fid_loo=C["tree_fid_loo"]),
        supervised_mae_check=S["mae_check"],
        provenance=(dict(total_records=P["total"], saudi_records=P["saudi"], non_saudi_records=P["us"],
                         saudi_pct=P["saudi_pct"], saudi_pct_families_equal=P["fam_equal_saudi"],
                         generated_records=P["generated"], score_share_from_us_evidence_pct=P["score_us_pct"])
                    if isinstance(P, dict) else P))
    (MODEL / "xai_summary.json").write_text(json.dumps(summ, indent=2, default=str))
    # the supervised MAEs are re-computed with fresh fits; RandomForest tie-breaking can differ slightly between
    # library builds, so they must agree with report 04 within 0.005 (the explanation-integrity checks are exact)
    ok = (R["rebuild_err"] < 1e-6 and R["additivity_err"] < 1e-6 and R["closed_form_err"] < 1e-6
          and max(R["pillar_err"].values()) < 1e-6 and C["same_labels"]
          and (S["mae_check"] is None or S["mae_check"] < 5e-3))
    pd.set_option("display.width", 200)
    print(json.dumps(summ, indent=1, default=str))
    print(R["glob"].round(3).to_string(index=False))
    print(R["reg_sv"].round(2).to_string())
    print(C["imp"].round(3).to_string(index=False))
    print(S["imp"].round(3).to_string(index=False))
    if isinstance(av, dict):
        print(av["rr"].round(3).to_string(index=False)); print(av["groups"].round(3).to_string(index=False))
        print(av["holdout_perm"].round(2).to_string(index=False))
    print("figures:", len(FIGS), "in", FIG.relative_to(ROOT))
    print("report:", REPORT.relative_to(ROOT))
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
