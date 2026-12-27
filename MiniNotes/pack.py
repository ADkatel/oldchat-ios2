from pathlib import Path
data=Path('MiniNotes/host.lua').read_bytes()
Path('MiniNotes/host.h').write_text('static const unsigned char hostBundle[] = {' + ','.join(map(str,data)) + '};\n')
