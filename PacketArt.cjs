// npm dependency sharp, only for building the 1x decorative packet header.
const sharp=require("sharp")
function gradient(id,colors) {
 return '<linearGradient id="'+id+'" x2="0" y2="1">'+colors.map((v,i)=>'<stop offset="'+i/(colors.length-1)+'" stop-color="#'+v+'"/>').join('')+'</linearGradient>'
}
const shape="M15 2H285Q298 2 298 15V145Q298 157 285 157H15Q2 157 2 145V15Q2 2 15 2Z"
const fold="M0 0H300V64Q150 144 0 64Z"
const cloud='<path d="M-9 132h32c9 0 9-12 1-12s-8 6-5 7c-15-5-14-22 1-23 10-21 33-16 38-2 16-1 16 22 2 22-8 0-8-10-3-10m-19 5c13-9 2-22-7-16s-4 17 1 11m11 18h37m-77 7h88" stroke="#fda846" fill="none" stroke-width="2.4" opacity=".37"/>'
const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="648" viewBox="0 0 300 162">
<defs>
${gradient("rim",["ffec9a","f49d3f","a0490d","ffbe46","ffe799"])}
${gradient("cover",["fc7550","e53d22","ce2316","bc1911","9d110e"])}
${gradient("base",["9c1411","a1150f","981309","c62510","e3441b"])}
${gradient("coin",["ffffda","ffc254","da8219","ffcb50"])}
${gradient("shine",["ffffff","ffd6ba","ff7d5e"])}
<clipPath id="frame"><path d="${shape}"/></clipPath>
<pattern id="fan" width="22" height="11" patternUnits="userSpaceOnUse"><path d="M0 11a11 11 0 0 1 22 0M4 11a7 7 0 0 1 14 0M8 11a3 3 0 0 1 6 0" fill="none" stroke="#ffbc60" stroke-width=".75"/></pattern>
</defs>
<path d="${shape}" fill="#521307" opacity=".25" stroke="#6a3e19" stroke-width="2" transform="translate(0 3)"/>
<g clip-path="url(#frame)">
<path d="${shape}" fill="url(#base)"/><rect width="300" height="160" fill="url(#fan)" opacity=".11"/>
${cloud}<g transform="translate(300 0)scale(-1 1)">${cloud}</g>
<path d="${fold}" transform="translate(0,4)" fill="#631307" stroke="#811408" stroke-width="4" opacity=".5"/>
<path d="${fold}" stroke="url(#rim)" stroke-width="3" fill="url(#cover)"/>
<path d="${shape}" fill="none" stroke="url(#rim)" stroke-width="4"/>
<path d="${shape}" fill="none" stroke="#8a2009" stroke-width="1.4"/>
<path d="M12 28V17Q12 9 20 9H52M288 28V17Q288 9 280 9H248M12 133V142Q12 150 20 150H41M288 133V142Q288 150 280 150H259" stroke="#ffd675" opacity=".75" fill="none"/>
<path d="M21 4H279Q290 4 292 14Q151 28 8 14Q10 4 21 4" fill="url(#shine)" opacity=".48"/>
<g fill="#ffe69c"><path d="M46 54l2 4 4 2-4 2-2 4-2-4-4-2 4-2zM254 54l2 4 4 2-4 2-2 4-2-4-4-2 4-2z"/></g>
<circle cx="150" cy="107" r="18" fill="#601608" opacity=".62"/>
<circle cx="150" cy="104" r="18" fill="url(#rim)" stroke="#95250b"/>
<circle cx="150" cy="104" r="15" fill="url(#coin)" stroke="#fff7ac" stroke-width="1.3"/>
<g transform="translate(150 104)rotate(45)"><rect x="-6" y="-6" width="12" height="12" rx="1.5" fill="#a43914" stroke="#feea89" stroke-width="2"/></g>
</g></svg>`
sharp(Buffer.from(svg)).resize(300,162).png().toFile("Cards/PacketHeader.png").catch(e=>{console.error(e);process.exitCode=1})
