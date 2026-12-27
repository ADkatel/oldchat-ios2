const sharp=require('sharp')
const icons=[
['moments','2da082','<circle cx="21" cy="21" r="7"/>'+Array.from({length:8},(_,i)=>'<path transform="rotate('+i*45+' 21 21)" d="M21 7L25 12"/>').join('')],
['groups','2870bb','<circle cx="18" cy="18" r="10"/><path d="M26 26L34 34M13 18H23M18 13V23"/>'],
['invites','4784cb','<rect x="7" y="12" width="28" height="19" rx="3"/><path d="M8 14L21 24 34 14"/>'],
['plaza','e28a17','<circle cx="21" cy="21" r="13"/><path d="M16 17V18M26 17V18M15 24Q21 32 27 24"/>'],
['pioneers','ab6527','<path d="M14 31L11 14 18 20 21 10 25 20 32 14 29 31ZM14 26H28"/>'],
['themes','8e5aac','<path d="M15 10Q21 19 27 10L36 16 31 22 28 20V32H14V20L11 22 6 16Z"/>'],
['apps','4575ae','<path d="M9 9H18V18H9ZM24 9H33V18H24ZM9 24H18V33H9ZM24 24H33V33H24Z"/>'],
['open','397f92','<path d="M14 14L7 21 14 28M28 14L35 21 28 28M24 10L18 32"/>'],
['favorites','e39121','<path fill="#fff8ca" d="M21 7L25 16 35 17 28 24 30 34 21 29 12 34 14 24 7 17 17 16Z"/>'],
['reports','bd4539','<path d="M21 7L33 12V21Q32 30 21 35Q10 30 9 21V12ZM21 15V22M21 27V27.5"/>'],
['wallet','b87a16','<circle cx="21" cy="21" r="14"/><path d="M15 13L21 21 27 13M21 21V30M15 21H27M15 25H27"/>'],
['settings','677587','<circle cx="21" cy="21" r="10" stroke-width="5"/><circle cx="21" cy="21" r="3"/>'+Array.from({length:8},(_,i)=>'<path stroke-width="4" transform="rotate('+i*45+' 21 21)" d="M21 7V10"/>').join('')]]
for(const [name,color,shape] of icons)sharp(Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="168" height="168" viewBox="0 0 42 42"><defs><linearGradient id="g" x2="0" y2="1"><stop stop-color="white" stop-opacity=".55"/><stop offset=".48" stop-color="white" stop-opacity=".12"/><stop offset=".51" stop-color="black" stop-opacity=".03"/><stop offset="1" stop-color="black" stop-opacity=".26"/></linearGradient></defs><rect x="1" y="1.5" width="40" height="40" rx="9" fill="#333" opacity=".4"/><rect x="1" y="1" width="40" height="39" rx="9" fill="#${color}" stroke="#36485c" stroke-opacity=".55"/><rect x="2" y="2" width="38" height="37" rx="8" fill="url(#g)" stroke="white" stroke-opacity=".5"/><g stroke="white" stroke-linejoin="round" stroke-linecap="round" stroke-width="2.5" fill="none">${shape}</g></svg>`)).resize(42).png().toFile('Cards/Menu-'+name+'.png')
