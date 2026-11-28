"""
AV-Ready-Saudi - table-level lineage diagram.

Reads the lineage hops written once in sql/05_metadata.sql (INSERT metadata.lineage_tables ... VALUES) and draws
raw files -> Bronze -> Silver -> prep -> Gold -> semantic with Graphviz:
    docs/figures/lineage_tables.dot   (source, editable)
    docs/figures/lineage_tables.png   (300 dpi, rendered with the `dot` command if it is installed)
Usage: python python/07_lineage_diagram.py
"""
import re
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SQL = ROOT / "sql" / "05_metadata.sql"
OUT = ROOT / "docs" / "figures"


def sql_tuples(block: str):
    """Split '(1, 2, N'a''b', 'c'), (...)' into Python tuples of strings / ints."""
    rows, row, tok, i, in_str = [], [], "", 0, False
    while i < len(block):
        ch = block[i]
        if in_str:
            if ch == "'" and i + 1 < len(block) and block[i + 1] == "'":
                tok += "'"; i += 2; continue
            if ch == "'":
                in_str = False; i += 1; continue
            tok += ch
        elif ch == "'":
            in_str = True
            if tok.strip() == "N": tok = ""
        elif ch == "(" and not row and not tok.strip():
            pass
        elif ch == ",":
            row.append(tok.strip()); tok = ""
        elif ch == ")":
            row.append(tok.strip()); rows.append(row); row, tok = [], ""
            while i + 1 < len(block) and block[i + 1] in ",\n ;": i += 1
        else:
            tok += ch
        i += 1
    return rows


def main():
    text = SQL.read_text(encoding="utf-8")
    m = re.search(r"INSERT metadata\.lineage_tables .*?VALUES\n(.*?);\nGO", text, flags=re.S)
    edges = sql_tuples(m.group(1))
    layer_style = {
        "raw": ("Raw files (Data/raw)", "#F2F2F2", "#7F7F7F"),
        "bronze": ("Bronze (raw text + provenance)", "#F6E3D3", "#A0522D"),
        "silver": ("Silver (clean, typed, keyed)", "#E8EAED", "#5F6368"),
        "prep": ("prep (work tables for Gold)", "#E3EEF9", "#3B6EA8"),
        "gold": ("Gold (ONE table)", "#FFF1C2", "#B8860B"),
        "semantic": ("semantic (metric views)", "#E2F3E6", "#2E7D32"),
    }
    raw_label = {
        "noaa_global_hourly": "NOAA Global Hourly\n90 CSV (13 SA + 4 US stations)",
        "gastat/": "GASTAT transport statistics\n4 XLSX workbooks",
        "gastat_population": "GASTAT census 2022\n1 CSV",
        "ca_dmv_disengagements": "CA DMV disengagements\n8 CSV",
        "ca_dmv_mileage": "CA DMV mileage\n8 CSV",
        "nhtsa_sgo": "NHTSA SGO ADS crashes\n2 CSV",
    }
    nodes, links = {}, []

    def node_id(name):
        return re.sub(r"[^A-Za-z0-9_]", "_", name)

    for e in edges:
        step, lf, src, lt, tgt, jt, jk = int(e[1]), e[2], e[3], e[4], e[5], e[7], e[8]
        if lf == "reference" or "reject_log" in tgt:
            nodes.setdefault(tgt, lt)
            continue
        if lf == "raw":
            key = next(k for k in raw_label if k in src)
            srcs = [raw_label[key]]
        else:
            srcs = [re.sub(r"\s*\(.*\)$", "", s).strip() for s in src.split(" + ")]
        for s in srcs:
            nodes.setdefault(s, lf)
            nodes.setdefault(tgt, lt)
            label = ""
            if lt == "gold":
                label = {"LEFT JOIN": "LEFT JOIN\n", "scalar (no join)": "scalar RR\n"}.get(jt, "")
                label += "" if jt.startswith("scalar") else jk.split(";")[0].replace(" = year", "").replace("s.region_code = r.region_code", "region_code + calendar")
            links.append((s, tgt, label))
    lines = ['digraph lineage {', '  graph [rankdir=LR, fontname="Helvetica", fontsize=11, nodesep=0.18, ranksep=0.9, dpi=300, '
             'label="AV-Ready-Saudi - table-level lineage (from metadata.lineage_tables). Boxes without arrows are lookup tables used in joins and the Silver reject log.", labelloc=t];',
             '  node [shape=box, style="rounded,filled", fontname="Helvetica", fontsize=9, penwidth=1.2];',
             '  edge [color="#8A8A8A", arrowsize=0.6, fontname="Helvetica", fontsize=7, fontcolor="#555555"];']
    for layer, (title, fill, line) in layer_style.items():
        members = [n for n, l in nodes.items() if l == layer]
        if not members:
            continue
        lines.append(f'  subgraph cluster_{layer} {{ label="{title}"; style="rounded"; color="{line}"; fontcolor="{line}";')
        for n in sorted(members):
            pen = ', penwidth=2.2' if layer == "gold" else ''
            lines.append(f'    {node_id(n)} [label="{n}", fillcolor="{fill}", color="{line}"{pen}];')
        lines.append('  }')
    for s, t, label in links:
        lab = f' [label="{label}"]' if label else ''
        lines.append(f'  {node_id(s)} -> {node_id(t)}{lab};')
    lines.append('}')
    OUT.mkdir(parents=True, exist_ok=True)
    dot_path = OUT / "lineage_tables.dot"
    dot_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {dot_path.relative_to(ROOT)} ({len(nodes)} objects, {len(links)} hops)")
    if shutil.which("dot"):
        png = OUT / "lineage_tables.png"
        subprocess.run(["dot", "-Tpng", str(dot_path), "-o", str(png)], check=True)
        print(f"wrote {png.relative_to(ROOT)}")
    else:
        print("Graphviz `dot` not found: the .dot file can be rendered later (brew install graphviz).")


if __name__ == "__main__":
    main()
