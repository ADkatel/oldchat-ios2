// Source artwork. Run with Node and sharp only when changing the 1x assets.
const sharp=require('sharp'), fs=require('fs')
fs.mkdirSync('Cards',{recursive:true})
function gradient(id, colors, axis='x2="0" y2="1"') {
  return '<linearGradient id="'+id+'" '+axis+'>'+colors.split(' ').map((c,i,a)=>'<stop offset="'+i/(a.length-1)+'" stop-color="#'+c+'"/>').join('')+'</linearGradient>'
}
const defs=gradient('red','ffad79 ee6242 d64025 c53119 ac2710 9d220d d25220')+
gradient('ivory','ffffff f5f5f6 e8e8e9 e0dfe1 d5d4d5 efefef')+gradient('file','fbfdff e1effc c2d9ed b9cfe6 d5e8f7')+
gradient('leather','ffe7b3 f2c682 d79847 b87429')+gradient('metal','514339 ffffff bababa 494648')+
gradient('gold','fffed5 ffe676 e89613 ad5216')+gradient('purse','ff5244 f4160c d80d06 b40e04 8c0e09')+
gradient('flap','ffbab0 ff3d2b f51d10 c50c03')+
'<linearGradient id="shine" x2="0" y2="1"><stop stop-color="white" stop-opacity=".93"/><stop offset="1" stop-color="white" stop-opacity=".04"/></linearGradient>'
const purse=`<rect x="20" y="15" width="45" height="49" rx="6" fill="#53120a" opacity=".55"/>
<rect x="20" y="12" width="45" height="49" rx="6" fill="url(#purse)" stroke="#900f00"/>
<path d="M21 47q6 -8 11 -1t10 -2t10 0t12 -2m-43 11q6 -8 11 -1t10 -2t10 0t12 -2" fill="none" stroke="#ff9082" opacity=".29"/>
<path d="M20 23v-5q0 -6 6 -6h33q6 0 6 6v5 Q42 43 20 23" fill="url(#flap)" stroke="#a81506"/>
<path d="M20 22 Q42 41 65 22" fill="none" stroke="#ffdf7e" stroke-width="2"/>
<circle cx="42.5" cy="36" r="10" fill="#660f07" opacity=".6"/><circle cx="42.5" cy="34" r="9.4" fill="url(#gold)" stroke="#fff8a7"/>
<path d="M38 29l4.5 6 4.5 -6m-4.5 6v5m-4 -6h8m-8 3h8" fill="none" stroke="#af1a0b" stroke-width="1.8"/>`
const head=`<path d="M31 48q0 -5 6 -7q5 -2 1 -7q-4 -11 5 -11q9 0 5 11q-4 5 1 7q6 2 6 7z" fill="#562a08" stroke="#ffde9b" stroke-width=".7"/>`
const book=group=>`<rect x="21" y="16" width="44" height="46" rx="6" fill="#523213" opacity=".53"/>
<rect x="21" y="13" width="44" height="46" rx="6" fill="url(#leather)" stroke="#8d5419"/>
<rect x="23" y="15" width="40" height="42" rx="5" stroke="#ffedb9" stroke-width="1" stroke-dasharray="2 1" fill="none"/>
${group?'<g transform="translate(7 10) scale(.65)">'+head+'</g><g transform="translate(25 10) scale(.65)">'+head+'</g>':''}
${head}${[22,34,46].map(y=>'<circle cx="24" cy="'+(y+2)+'" r="3" fill="#563515"/><rect x="16" y="'+y+'" width="10" height="4" rx="2" stroke="#544637" stroke-width=".5" fill="url(#metal)"/>').join('')}`
const file=`<path d="M25 13H51L62 24V60H25Z" fill="#8199ab" transform="translate(1 2)"/>
<path d="M25 13H51L62 24V60H25Z" fill="white" stroke="#567fa3"/><path d="M51 13V24H62" stroke="#567fa3" fill="#c9e0f0"/>
<path d="M31 31H55M31 37H55M31 43H55M31 49H47" stroke="#7c9cc2" stroke-width="2"/>`
async function render(kind,out){
 const red=kind==='Packet', blue=kind==='Document', tone=red?'red':blue?'file':'ivory'
 const shape='M23 1H181Q196 1 196 16V58Q196 73 181 73H23Q8 73 8 58V25C6 23 3 21 1 19C5 19.4 7 18.7 8 17C8 7 13 1 23 1Z'
 const svg=`<svg width="792" height="312" viewBox="0 0 198 78" xmlns="http://www.w3.org/2000/svg"><defs>${defs}<clipPath id="edge"><path d="${shape}"/></clipPath></defs>
 <g transform="${out?'translate(198 0) scale(-1 1)':'translate(0 0)'}">
 <path d="${shape}" transform="translate(0 2)" stroke="#253040" stroke-width="2" fill="#263744" opacity=".23"/>
 <path d="${shape}" fill="url(#${tone})" stroke="${red?'#8e1e0b':'#939698'}"/>
 <g clip-path="url(#edge)"><path d="${shape}" fill="none" stroke="${red?'#ffcd7b':'white'}" stroke-width="3" opacity=".65"/>
 <rect x="15" y="3" width="174" height="13" rx="7" fill="url(#shine)"/></g></g>
 <g transform="translate(${out?-5:0} 0)">${red?purse:blue?file:book(kind==='Group')}
 ${red?'<path d="M125 72q1 -9 10 -9q7 -16 19 -6q7 -18 19 -11q6 -7 16 -5M159 71c-17 -14 -29 1 -18 1m45 -9c-5 10 -22 4 -16 -6q5 -8 11 -3q4 5 -2 5" stroke="#ffd049" opacity=".39" fill="none" stroke-width="3.5"/>':'<path d="M74 38.5H170" stroke="#888" opacity=".45"/><path d="M74 39.5H170" stroke="white"/><path d="M175 32l6 6 -6 6" stroke="#85868a" fill="none" stroke-width="3"/>'}</g></svg>`
 await sharp(Buffer.from(svg)).resize(198,78).png().toFile('Cards/'+kind+(out?'Out':'In')+'.png')
}
for(const kind of ['Packet','Person','Group','Document']) for(const out of [false,true]) render(kind,out)
