// Static 1x artwork. This is a build-time task, never run in the chat renderer.
const sharp=require('sharp')
const rays=Array.from({length:18},(_,i)=>'<path d="M24 24L19 -13H27Z" transform="rotate('+i*20+' 24 24)" fill="#ecfbff" opacity=".064"/>').join('')
const seal='<path d="M18 22a8 8 0 1 0 6 7V18a8 8 0 1 1 6 8" stroke-linecap="round" fill="none" stroke-width="3.8"/>'
const shapes={
 MiniSeal:`<defs><linearGradient id="blue" x2="0" y2="1"><stop stop-color="#5b9add"/><stop offset=".5" stop-color="#174a96"/><stop offset="1" stop-color="#326fc1"/></linearGradient>
 <linearGradient id="gloss" x2="0" y2="1"><stop stop-color="white" stop-opacity=".91"/><stop offset=".39" stop-color="#daeaff" stop-opacity=".53"/><stop offset="1" stop-color="#7bb1ee" stop-opacity=".17"/></linearGradient>
 <clipPath id="edge"><rect x="2" y="2" width="44" height="44" rx="8"/></clipPath></defs>
 <rect x="1" y="2" width="46" height="46" rx="9" fill="#223449" opacity=".3"/>
 <rect x="1" y="1" width="46" height="45.5" rx="9" fill="url(#blue)" stroke="#193e71"/>
 <g clip-path="url(#edge)">${rays}<path d="M0 0H48V20Q25 28 0 20Z" fill="url(#gloss)"/></g>
 <rect x="2" y="2" width="44" height="43.5" rx="8" stroke="white" opacity=".35" fill="none"/>
 <g stroke="#102d59" transform="translate(0 1)">${seal}</g><g stroke="#f3f8ff">${seal}</g>`,
 VideoPlay:`<circle cx="24" cy="25" r="22" fill="#08101e" opacity=".38"/><circle cx="24" cy="24" r="20.5" fill="#14202e" fill-opacity=".72" stroke="white" stroke-width="2"/><path d="M5 20A19.4 19.4 0 0 1 43 20Q24 28 5 20" fill="white" opacity=".25"/><path d="M19 13L36 24L19 35Z" fill="#fff" stroke="white" stroke-width="1.5" stroke-linejoin="round"/>`
}
async function render(){
 for(const [name,body] of Object.entries(shapes)){
  const src='<svg xmlns="http://www.w3.org/2000/svg" width="384" height="384" viewBox="0 0 48 48">'+body+'</svg>'
  await sharp(Buffer.from(src)).resize(44,44).png().toFile('Cards/'+name+'.png')
 }
}
render().catch(e=>{console.error(e);process.exitCode=1})
