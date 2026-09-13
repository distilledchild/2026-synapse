#!/usr/bin/env python3
"""Bundle licenses, exact dependency versions, and a signed helper checksum."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

app = Path(sys.argv[1]).resolve()
resources = app / 'Contents/Resources'
raw = subprocess.check_output(['go', 'list', '-m', '-json', 'all'], text=True)
decoder = json.JSONDecoder()
modules = []
while raw.strip():
    module, end = decoder.raw_decode(raw.lstrip())
    raw = raw.lstrip()[end:]
    modules.append(module)
notices = ['WhatsApp connection dependencies', '', 'Synapse is an independent client using the unofficial whatsmeow library.', 'Exact source versions can be downloaded with: go mod download (see the source ZIP).', '']
for module in modules:
    if module.get('Main') or 'Dir' not in module:
        continue
    source = Path(module['Dir'])
    name = module['Path'].replace('/', '_')
    notices.append(f"{module['Path']} {module.get('Version', '')}")
    licenses = [p for p in source.iterdir() if p.is_file() and (p.name.lower().startswith(('license', 'copying', 'notice')))]
    if not licenses:
        raise SystemExit('Missing dependency license: ' + module['Path'])
    for license in licenses:
        (resources / 'WhatsAppLicenses' / (name + '-' + license.name + '.txt')).write_bytes(license.read_bytes())
(resources / 'WhatsAppDependencies.txt').write_text('\n'.join(notices) + '\n')
helper = app / 'Contents/MacOS/SynapseWhatsApp'
(resources / 'WhatsAppHelper.sha256').write_text(hashlib.sha256(helper.read_bytes()).hexdigest() + '\n')
print('WhatsApp helper and dependency licenses bundled')
