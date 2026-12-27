-- Closed environment for ZIP modules. No platform object or filesystem is exposed.
local base, cache, state, ui, tabs, events = {}, {}, {}, {}, {}, {}
local title, message, page, handles, stack, widgets = "", "", nil, {}, {}, {}
local env = {assert=assert,error=error,ipairs=ipairs,pairs=pairs,next=next,select=select,
             tonumber=tonumber,tostring=tostring,type=type,math=math,table=table,string=string,ui=ui}
env._G=env
local function noop() end
local function msg(s) message=tostring(s or ""):sub(1,200) end
local function unavailable() error("unsupported API") end
local function node(kind,t)
  if type(t)~="table" then t={text=t} end
  t.kind=kind
  t.toggle=function(self) self.visible=self.visible==false return self.visible end
  t.refresh=noop
  t.set_text=function(self,s) self.text=s end
  return t
end
for k in ("text page input button column row scroll hscroll cell card section stack listview switch checkbox tag divider spacer segmented radio tabs grid badge progress loading_view avatar bubble icon slider select image canvas web"):gmatch("%S+") do
  ui[k]=function(t) return node(k,t) end
end
ui.toast=msg
ui.alert=function(t) msg(t.message or t.title or t) end
ui.hide_keyboard=noop
env.async=function(fn) return fn() end
env.os={time=now}
env.app={now=function()return now()*1000 end,log=noop,on=function(k,f)events[k]=f end,
 emit=function(k,...) if events[k] then events[k](...) end end,cancel=noop,delay=unavailable,interval=unavailable}
env.storage={get=function(k,d) if state[k]==nil then return d end return state[k] end,
 set=function(k,v)
   assert(type(k)=="string" and #k<=128 and not k:find("%z"))
   assert(v==nil or type(v)=="number" or type(v)=="boolean" or (type(v)=="string" and #v<=4096))
   state[k]=v
 end,clear=function() state={} end,keys=function() local a={} for k in pairs(state)do a[#a+1]=k end return a end}
env.nav={set_title=function(t) title=t end,depth=function() return #stack+1 end,
 push=function(f,...) assert(#stack<5); stack[#stack+1]=page;page=f(...);title=page.title end,
 pop=function() if #stack>0 then page=table.remove(stack);title=page.title end end}
local function requireModule(k)
  if not cache[k] then
    local f=assert(base[k] or base[(k:gsub("%.","/"))],"missing module")
    cache[k]=true
    cache[k]=f() or true
  end
  return cache[k]
end
env.require=requireModule
local function add(kind,text,detail,v)
  assert(#widgets<120)
  handles[#widgets+1]=v or false
  widgets[#widgets+1]={kind,tostring(text or ""):sub(1,512),tostring(detail or ""):sub(1,256)}
end
local function visit(v,depth)
  if type(v)~="table" or v.visible==false then return end
  assert(depth<20)
  local k=v.kind
  local t=v.text or v.title or v.label or v.name
  if k=="button" or k=="cell" or v.on_click then add("button",t or "打开",v.subtitle or v.detail,v)
  elseif k=="switch" or k=="checkbox" then add("switch",t or "开关",(v.checked or v.value) and "1" or "0",v)
  elseif k=="input" then add("input",v.text,v.hint,v)
  elseif k=="text" or k=="tag" or k=="badge" or k=="bubble" then add("text",t)
  elseif k=="listview" then
    for i,n in ipairs(v.items or {}) do
      if i>30 then break end
      local item=v.render and v.render(n,i) or n
      if type(item)=="table" then visit(item,depth+1) else add("text",item) end
    end
  elseif k=="tabs" then visit((v.items[v.selected or 1] or {}).view,depth+1)
  elseif k=="web" or k=="canvas" or k=="image" or k=="slider" or k=="select" then add("text","暂未适配 · "..k)
  elseif t and k~="icon" then add("text",t) end
  if v.children then for _,child in ipairs(v.children) do visit(child,depth+1) end end
  if v.child then visit(v.child,depth+1) end
end
local function draw()
  handles,widgets={},{}
  assert(type(page)=="table" and page.kind=="page","missing page")
  if #stack>0 then add("button","返回上页",nil,{on_click=env.nav.pop}) end
  for i,a in ipairs(page.actions or {}) do add("button",a.text or a.icon or "操作",nil,a) end
  if page.tabs then
    for i,t in ipairs(page.tabs) do
      add("button",t.title,i==(page.selected or 1) and "当前" or "",{on_click=function()
        local same=page.selected==i; page.selected=i
        if page.on_tab then page.on_tab(i,same) end
      end})
    end
    visit(page.tabs[page.selected or 1].view,0)
  elseif page.body then visit(page.body,0)
  else for _,v in ipairs(page.children or {}) do visit(v,0) end end
  local entries,size={},0
  for k,v in pairs(state) do
    assert(#entries<100);size=size+#k+#tostring(v);assert(size<=32768)
    entries[#entries+1]={k,type(v),tostring(v)}
  end
  local m=message;message=""
  return {tostring(title or page.title or "小程序"):sub(1,80),widgets,entries,m}
end
function install(name,code)
  assert(not base[name]);base[name]=assert(load(code,name,"t",env))
end
function restore(k,t,v)
  if t=="boolean" then state[k]=v=="true" elseif t=="number" then state[k]=tonumber(v) else state[k]=v end
end
function start(entry)
  page=requireModule(entry)
  if type(page)=="function" then page=page({}) end
  title=page.title
  if page.on_resume then page.on_resume() end
  return draw()
end
function event(i,value)
  local v=assert(handles[i])
  if v.kind=="input" then
    v.text=value
    if v.on_change then v.on_change(value) end
    if v.on_submit then v.on_submit(value) end
  elseif v.kind=="switch" or v.kind=="checkbox" then
    v.checked=value=="1";v.value=v.checked
    if v.on_change then v.on_change(v.checked) end
  elseif v.on_click then v.on_click() end
  return draw()
end

local function encode(v,depth)
  depth=depth or 0
  assert(depth<12)
  local kind=type(v)
  if kind=="nil" then return "null" end
  if kind=="number" or kind=="boolean" then return tostring(v) end
  if kind=="string" then return '"'..v:gsub('[%c"\\]',function(c) return string.format("\\u%04x",c:byte()) end)..'"' end
  local parts={}
  if #v>0 or not next(v) then
    for _,val in ipairs(v) do parts[#parts+1]=encode(val,depth+1) end
    return "["..table.concat(parts,",").."]"
  end
  for k,val in pairs(v) do parts[#parts+1]=encode(tostring(k),depth+1)..":"..encode(val,depth+1) end
  return "{"..table.concat(parts,",").."}"
end
env.json={encode=encode}
