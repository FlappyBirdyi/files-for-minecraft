-- CENTRAL CITY | MULTI-SCREEN ADVERTISING
-- OpenComputers / OpenOS (Minecraft 1.12.2)
-- Usage: advert_multi.lua [raw HTTPS repository directory] [number of adverts]

local component = require("component")
local computer = require("computer")
local gpu = component.gpu
local args = {...}

-- SETTINGS
local AD_COUNT = 14
local SHOW_SECONDS = 15
local REFRESH_SECONDS = 300

-- Empty = all screens on this computer's OC network.
-- Add specific screen addresses here to restrict the billboard system.
local SCREEN_ADDRESSES = {}

local base = args[1]
if args[2] then AD_COUNT = tonumber(args[2]) or AD_COUNT end
AD_COUNT = math.max(1, math.min(100, math.floor(AD_COUNT)))
if base and not base:match("^https://") then
  error("Use the raw HTTPS repository directory URL.")
end
if base and base:sub(-1) ~= "/" then base=base.."/" end

local ads = {}
local stage, stageW, stageH
local bufferDisabled = false
local originalScreen = gpu.getScreen()
local cursor = 0

local function checkInterrupt(err)
  if tostring(err):lower():find("interrupt",1,true) then
    error(err,0)
  end
end

-- Validates and stores one OCAD1 image from the existing adverts.
local function parse(data)
  if type(data) ~= "string" or #data > 100000 then return nil end
  local lines = {}
  for s in data:gmatch("[^\r\n]+") do lines[#lines+1]=s end
  if not lines[1] or not lines[2] then return nil end
  local iw,ih,n = lines[1]:match("^OCAD1 (%d+) (%d+) (%d+)$")
  iw,ih,n=tonumber(iw),tonumber(ih),tonumber(n)
  if iw~=160 or ih~=100 or not n or n<1 or n>256 then return nil end
  if #lines~=ih+2 then return nil end
  local colors={}
  for word in lines[2]:gmatch("%S+") do
    if not word:match("^%x%x%x%x%x%x$") then return nil end
    colors[#colors+1]=tonumber(word,16)
  end
  if #colors~=n then return nil end
  local rows={}
  for y=1,ih do
    local row=lines[y+2]
    if #row~=2*iw or row:find("[^%x]") then return nil end
    local bytes={}
    for x=1,#row,2 do
      local k=tonumber(row:sub(x,x+1),16)
      if k>=n then return nil end
      bytes[#bytes+1]=string.char(k)
    end
    rows[y]=table.concat(bytes)
  end
  return {w=iw,h=ih,colors=colors,rows=rows}
end

local function path(i)
  return "/home/advert"..i..".txt"
end

local function readCache(i)
  local f=io.open(path(i),"rb")
  if not f then return end
  local data=f:read("*a")
  f:close()
  ads[i]=parse(data)
end

local function refresh()
  if not base then return end
  local ok,internet=pcall(require,"internet")
  if not ok then checkInterrupt(internet); return end
  for i=1,AD_COUNT do
    local success,data=pcall(function()
      local chunks,total={},0
      for chunk in internet.request(base.."advert"..i..".txt") do
        total=total+#chunk
        if total>100000 then error("Image too large") end
        chunks[#chunks+1]=chunk
      end
      return table.concat(chunks)
    end)
    if success then
      local image=parse(data)
      if image then
        ads[i]=image
        local f=io.open(path(i),"wb")
        if f then
          f:write(data)
          f:close()
        end
      end
    else
      checkInterrupt(data)
    end
  end
end

-- Discover screens in a stable order.
local function screens()
  local list={}
  for address in component.list("screen") do
    if #SCREEN_ADDRESSES==0 then
      list[#list+1]=address
    else
      for _,allowed in ipairs(SCREEN_ADDRESSES) do
        if allowed==address then list[#list+1]=address; break end
      end
    end
  end
  table.sort(list)
  return list
end

local function validAds()
  local list={}
  for i=1,AD_COUNT do
    if ads[i] then list[#list+1]=i end
  end
  return list
end

-- The same GPU is rebound to each screen without resetting it.
local function bind(address)
  pcall(function() gpu.setActiveBuffer(0) end)
  local ok,err=gpu.bind(address,false)
  if not ok then error(tostring(err or "Screen bind failed")) end
  component.proxy(address).turnOn()
  local depth=gpu.maxDepth()
  if gpu.getDepth()~=depth then gpu.setDepth(depth) end
  local maxW,maxH=gpu.maxResolution()
  local w,h=math.min(maxW,160),math.min(maxH,50)
  local oldW,oldH=gpu.getResolution()
  if oldW~=w or oldH~=h then gpu.setResolution(w,h) end
  return w,h
end

local function freeStage()
  pcall(function() gpu.setActiveBuffer(0) end)
  if stage then pcall(function() gpu.freeBuffer(stage) end) end
  stage,stageW,stageH=nil,nil,nil
end

-- Reuse one offscreen VRAM buffer (if this OC version supports it).
local function getStage(w,h)
  if bufferDisabled then return nil end
  if stage and stageW==w and stageH==h then return stage end
  freeStage()
  local ok,id=pcall(function() return gpu.allocateBuffer(w,h) end)
  if not ok then checkInterrupt(id) end
  if not ok or type(id)~="number" or id<=0 then
    bufferDisabled=true
    return nil
  end
  stage,stageW,stageH=id,w,h
  return stage
end

-- Two image pixels per text cell, using the upper-half block glyph.
local function pixel(image,x,y,left,top,dw,dh)
  if x<left or x>=left+dw or y<top or y>=top+dh then return 0 end
  local xx=math.floor((x-left)*image.w/dw)+1
  local yy=math.floor((y-top)*image.h/dh)+1
  return image.colors[image.rows[yy]:byte(xx)+1]
end

local function paint(image,w,h,grouped)
  local scale=math.min(w/image.w,2*h/image.h)
  local dw,dh=math.max(1,math.floor(image.w*scale)),
              math.max(1,math.floor(image.h*scale))
  local left=math.floor((w-dw)/2)+1
  local top=math.floor((2*h-dh)/2)+1
  local groups,oldFG,oldBG={},nil,nil
  local function put(x,y,n,fg,bg)
    if oldFG~=fg then gpu.setForeground(fg); oldFG=fg end
    if oldBG~=bg then gpu.setBackground(bg); oldBG=bg end
    gpu.set(x,y,string.rep(fg==bg and " " or "▀",n))
  end
  for y=1,h do
    local x=1
    while x<=w do
      local fg=pixel(image,x,2*y-1,left,top,dw,dh)
      local bg=pixel(image,x,2*y,left,top,dw,dh)
      local first=x
      x=x+1
      while x<=w and
        pixel(image,x,2*y-1,left,top,dw,dh)==fg and
        pixel(image,x,2*y,left,top,dw,dh)==bg do
        x=x+1
      end
      if grouped then
        local key=fg*16777216+bg
        local g=groups[key]
        if not g then g={fg=fg,bg=bg,runs={}}; groups[key]=g end
        g.runs[#g.runs+1]={first,y,x-first}
      else
        put(first,y,x-first,fg,bg)
      end
    end
  end
  if grouped then
    for _,g in pairs(groups) do
      for _,r in ipairs(g.runs) do
        put(r[1],r[2],r[3],g.fg,g.bg)
      end
    end
  end
end

local function show(address,image)
  local w,h=bind(address)
  if not image then
    gpu.setForeground(0xFFCC00)
    gpu.setBackground(0)
    gpu.fill(1,1,w,h," ")
    local message="NO ADS - CHECK FILES"
    gpu.set(math.max(1,math.floor((w-#message)/2)+1),
      math.max(1,math.floor(h/2)),message:sub(1,w))
    return
  end
  local id=getStage(w,h)
  if id then
    local ok,err=pcall(function()
      gpu.setActiveBuffer(id)
      paint(image,w,h,true)
      gpu.setActiveBuffer(0)
      local copied=gpu.bitblt(0,1,1,w,h,id,1,1)
      if copied==false then error("VRAM copy failed") end
    end)
    if ok then return end
    freeStage()
    checkInterrupt(err)
    bufferDisabled=true
  end
  -- Older versions: the previous image is overwritten row by row.
  paint(image,w,h,false)
end

local function run()
  for i=1,AD_COUNT do readCache(i) end
  if #validAds()==0 then refresh() end
  local nextRefresh=computer.uptime()+REFRESH_SECONDS

  -- A separate valid advertisement is selected for each connected screen.
  -- Each batch continues where the previous batch ended.
  while true do
    local targets=screens()
    local available=validAds()
    if #targets==0 then
      os.sleep(2)
    else
      if #available>0 then cursor=cursor%#available end
      local shown=0
      for index,address in ipairs(targets) do
        local id
        if #available>0 then
          id=available[((cursor+index-1)%#available)+1]
        end
        local ok,err=pcall(show,address,id and ads[id] or nil)
        if ok then shown=shown+1 else checkInterrupt(err) end
      end
      if #available>0 then
        cursor=(cursor+#targets)%#available
      end
      -- Do not advance to the next batch before all screens are drawn.
      os.sleep(shown>0 and SHOW_SECONDS or 2)
    end

    if base and computer.uptime()>=nextRefresh then
      refresh()
      nextRefresh=computer.uptime()+REFRESH_SECONDS
    end
  end
end

local success,err=pcall(run)
freeStage()
if originalScreen then
  pcall(function() gpu.bind(originalScreen,false) end)
end
if not success then print(tostring(err)) end
