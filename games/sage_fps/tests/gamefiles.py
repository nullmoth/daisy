"""The game files the tests read: the original KW exe (DAISY's game folder keeps it as .orig once the exe is baked)."""
import os
_kw = os.environ.get('SAGE_KW_DAT', os.path.expanduser('~/Library/Application Support/DAISY/Games/KW/data/RetailExe/1.2/cnc3ep1.dat'))
KW = _kw + '.orig' if os.path.exists(_kw + '.orig') else _kw
