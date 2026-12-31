import sys
from pathlib import Path
data=Path('MiniNotes/host.lua').read_bytes()
Path(sys.argv[1] if len(sys.argv)>1 else 'MiniNotes/host.h').write_text('static const unsigned char hostBundle[] = {' + ','.join(map(str,data)) + '};\n')
