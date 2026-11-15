"""Génère la documentation Proxmox en fichiers autonomes, lisibles d'un double-clic :
  docs/deploiement_proxmox.html  (images incluses dans le fichier)
  docs/deploiement_proxmox.pdf   (via Chrome / Chromium)

Prérequis : python3 -m venv /tmp/docvenv && /tmp/docvenv/bin/pip install markdown playwright
            (Chrome installé ; sinon : /tmp/docvenv/bin/playwright install chromium)
Usage     : /tmp/docvenv/bin/python scripts/build_doc_proxmox.py
"""
import base64, mimetypes, pathlib, re
import markdown

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
SRC = DOCS / "deploiement_proxmox.md"

md = SRC.read_text(encoding="utf-8")
# Les liens vers d'autres fichiers .md n'existent pas dans le PDF : on garde le texte
md = re.sub(r"\[([^\]]+)\]\((?!https?:)[^)]+\.md\)", r"\1", md)
body = markdown.markdown(md, extensions=["tables", "fenced_code", "sane_lists"])

def inline(m):
    alt, src = m.group(1), m.group(2)
    path = (DOCS / src).resolve()
    mime = mimetypes.guess_type(path.name)[0] or "image/png"
    data = base64.b64encode(path.read_bytes()).decode()
    # Les schémas (SVG) ont chacun une page entière en paysage : lisibles à l'impression
    cls = ' class="wide"' if path.suffix == ".svg" else ""
    return f'<figure{cls}><img alt="{alt}" src="data:{mime};base64,{data}"><figcaption>{alt}</figcaption></figure>'

body = re.sub(r'<img alt="([^"]*)" src="([^"]+)"\s*/?>', inline, body)
# Une image seule dans un paragraphe : pas de <p> autour de la figure
body = re.sub(r"<p>\s*(<figure>.*?</figure>)\s*</p>", r"\1", body, flags=re.S)

CSS = """
@page { size: A4; margin: 14mm 12mm; }
@page wide { size: A4 landscape; margin: 10mm; }
figure.wide { page: wide; }
@media print { figure.wide img { width: 100%; max-height: 175mm; object-fit: contain; border: none; } }
:root { --ink:#0f172a; --muted:#475569; --line:#e2e8f0; --accent:#4f46e5; --code:#f1f5f9; }
* { box-sizing: border-box; }
body { margin: 0 auto; max-width: 1000px; padding: 32px 24px 64px; color: var(--ink); background: #fff;
       font: 15px/1.6 "Segoe UI", Helvetica, Arial, sans-serif; }
h1 { font-size: 30px; margin: 0 0 6px; color: var(--accent); }
h2 { font-size: 22px; margin: 40px 0 12px; padding-bottom: 6px; border-bottom: 2px solid var(--line);
     break-after: avoid; }
h3 { font-size: 17px; margin: 26px 0 8px; break-after: avoid; }
p, li { color: #1e293b; }
blockquote { margin: 16px 0; padding: 10px 16px; border-left: 4px solid #f59e0b; background: #fffbeb; }
table { width: 100%; border-collapse: collapse; margin: 12px 0 18px; font-size: 13.5px; break-inside: avoid; }
th, td { border: 1px solid var(--line); padding: 7px 10px; text-align: left; vertical-align: top; }
th { background: #f8fafc; }
code { background: var(--code); padding: 1px 5px; border-radius: 4px; font: 13px ui-monospace, Consolas, monospace; }
pre { background: #0d1117; color: #e6edf3; padding: 14px 16px; border-radius: 8px; overflow-x: auto;
      break-inside: avoid; }
pre code { background: none; padding: 0; color: inherit; font-size: 12.5px; }
figure { margin: 14px 0 22px; break-inside: avoid; }
figure img { display: block; max-width: 100%; height: auto; border: 1px solid var(--line); border-radius: 8px; }
figcaption { font-size: 12.5px; color: var(--muted); margin-top: 6px; font-style: italic; }
a { color: var(--accent); }
"""

html = f"""<!doctype html><html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lab DevSecOps sur Proxmox</title><style>{CSS}</style></head>
<body>{body}</body></html>"""

out_html = DOCS / "deploiement_proxmox.html"
out_html.write_text(html, encoding="utf-8")
print(out_html)

try:
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        try:
            b = p.chromium.launch(channel="chrome")
        except Exception:
            b = p.chromium.launch()
        pg = b.new_page()
        pg.goto(out_html.as_uri(), wait_until="load")
        out_pdf = DOCS / "deploiement_proxmox.pdf"
        pg.pdf(path=str(out_pdf), print_background=True, prefer_css_page_size=True,
               margin={"top": "14mm", "bottom": "14mm", "left": "12mm", "right": "12mm"},
               display_header_footer=True, header_template="<span></span>",
               footer_template='<div style="font-size:9px;width:100%;text-align:center;color:#64748b">'
                               'Lab DevSecOps sur Proxmox · Chaouki Boussayri · page <span class="pageNumber"></span>'
                               ' / <span class="totalPages"></span></div>')
        b.close()
        print(out_pdf)
except ImportError:
    print("playwright absent : HTML seulement")
