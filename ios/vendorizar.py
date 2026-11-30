# Coloca o Tailwind, o leitor de capas e as fontes DENTRO do app (abre sem internet no carro),
# igual o app Android faz. Uso: python3 vendorizar.py <pasta site>
import os, re, sys, urllib.request
site = sys.argv[1]
vend = os.path.join(site, 'vendor'); os.makedirs(vend, exist_ok=True)
ua = {'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1'}
def get(u):
    return urllib.request.urlopen(urllib.request.Request(u, headers=ua), timeout=60).read()
p = os.path.join(site, 'index.html')
html = open(p, encoding='utf-8').read()
for n, u in enumerate(re.findall(r'<script src="(https://[^"]+)"', html)):
    try:
        open(os.path.join(vend, 'lib%d.js' % n), 'wb').write(get(u))
        html = html.replace('src="%s"' % u, 'src="vendor/lib%d.js"' % n)
    except Exception as e:
        print('sem', u, e)
for href in re.findall(r'<link href="(https://fonts\.googleapis\.com/[^"]+)"', html):
    try:
        css = get(href.replace('&amp;', '&')).decode('utf-8')
        for j, u in enumerate(sorted(set(re.findall(r'url\((https://fonts\.gstatic\.com/[^)]+)\)', css)))):
            fn = 'font%d.%s' % (j, u.rsplit('.', 1)[-1])
            open(os.path.join(vend, fn), 'wb').write(get(u))
            css = css.replace(u, fn)
        open(os.path.join(vend, 'fonts.css'), 'w', encoding='utf-8').write(css)
        html = html.replace('href="%s"' % href, 'href="vendor/fonts.css"')
    except Exception as e:
        print('sem fontes', e)
open(p, 'w', encoding='utf-8').write(html)
print('pronto')
