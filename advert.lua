-- Central City / four-ad digital billboard for OpenComputers.
-- Usage: advert.lua [https://raw.githubusercontent.com/USER/REPO/main/]
local component = require("component")
local computer = require("computer")
local gpu = component.gpu
local args = {...}
local base = args[1]
local SHOW_SECONDS, REFRESH_SECONDS = 15, 300
local count = 4
local ads = {}
local stage

if base and base:sub(-1) ~= "/" then base = base .. "/" end
if base and not base:match("^https://") then
  error("Use a raw HTTPS repository URL.")
end

local function parse(data)
  if type(data) ~= "string" or #data > 100000 then return nil end
  local lines = {}
  for s in data:gmatch("[^\r\n]+") do lines[#lines+1] = s end
  if not lines[1] or not lines[2] then return nil end
  local iw,ih,n = lines[1]:match("^OCAD1 (%d+) (%d+) (%d+)$")
  iw,ih,n = tonumber(iw),tonumber(ih),tonumber(n)
  if iw ~= 160 or ih ~= 100 or not n or n < 1 or n > 256 then return nil end
  if #lines ~= ih+2 then return nil end
  local colors = {}
  for word in lines[2]:gmatch("%S+") do
    if not word:match("^%x%x%x%x%x%x$") then return nil end
    colors[#colors+1] = tonumber(word,16)
  end
  if #colors ~= n then return nil end
  local rows = {}
  for y=1,ih do
    local row = lines[y+2]
    if #row ~= 2*iw or row:find("[^%x]") then return nil end
    local bytes = {}
    for x=1,#row,2 do
      local k = tonumber(row:sub(x,x+1),16)
      if k >= n then return nil end
      bytes[#bytes+1] = string.char(k)
    end
    rows[y] = table.concat(bytes)
  end
  return {w=iw,h=ih,colors=colors,rows=rows}
end

local function path(i)
  return "/home/advert"..i..".txt"
end

local function load(i)
  local f = io.open(path(i),"rb")
  if not f then return end
  local data = f:read("*a")
  f:close()
  ads[i] = parse(data)
end

local function refresh()
  if not base then return end
  local ok, internet = pcall(require,"internet")
  if not ok then return end
  for i=1,count do
    local success,data = pcall(function()
      local chunks, total = {},0
      for chunk in internet.request(base.."advert"..i..".txt") do
        total = total + #chunk
        if total > 100000 then error("Image too large") end
        chunks[#chunks+1] = chunk
      end
      return table.concat(chunks)
    end)
    if success then
      local image = parse(data)
      if image then
        ads[i] = image
        local f = io.open(path(i),"wb")
        if f then
          f:write(data)
          f:close()
        end
      end
    end
  end
end

-- The screen displays two vertical pixels per character.
-- Select the highest supported color depth and resolution.
pcall(function() gpu.setActiveBuffer(0) end)
gpu.setDepth(gpu.maxDepth())
local maxW,maxH = gpu.maxResolution()
local w,h = math.min(maxW,160),math.min(maxH,50)
gpu.setResolution(w,h)
local ok,id = pcall(function()
  return gpu.allocateBuffer(w,h)
end)
if ok and type(id) == "number" and id > 0 then stage = id end

local function pixel(image,x,y,left,top,dw,dh)
  if x < left or x >= left+dw or y < top or y >= top+dh then
    return 0
  end
  local xx=math.floor((x-left)*image.w/dw)+1
  local yy=math.floor((y-top)*image.h/dh)+1
  return image.colors[image.rows[yy]:byte(xx)+1]
end

local function paint(image,grouped)
  local scale=math.min(w/image.w,2*h/image.h)
  local dw,dh=math.max(1,math.floor(image.w*scale)),
              math.max(1,math.floor(image.h*scale))
  local left=math.floor((w-dw)/2)+1
  local top=math.floor((2*h-dh)/2)+1
  local groups, fgOld,bgOld = {},nil,nil
  local function put(x,y,n,fg,bg)
    if fgOld ~= fg then gpu.setForeground(fg); fgOld=fg end
    if bgOld ~= bg then gpu.setBackground(bg); bgOld=bg end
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

local function show(image)
  if stage then
    local success=pcall(function()
      gpu.setActiveBuffer(stage)
      paint(image,true)
      gpu.setActiveBuffer(0)
      gpu.bitblt(0,1,1,w,h,stage,1,1)
    end)
    if success then return end
    pcall(function() gpu.setActiveBuffer(0) end)
    pcall(function() gpu.freeBuffer(stage) end)
    stage=nil
  end
  -- Older OC builds: no clear between images, use row-by-row updates.
  paint(image,false)
end

local function missing()
  gpu.setBackground(0)
  gpu.setForeground(0xFFCC00)
  gpu.fill(1,1,w,h," ")
  local msg="NO ADVERTS - CHECK FILES"
  gpu.set(math.max(1,math.floor((w-#msg)/2)+1),
          math.max(1,math.floor(h/2)),msg:sub(1,w))
end

local function run()
  for i=1,count do load(i) end
  refresh()
  local nextRefresh=computer.uptime()+REFRESH_SECONDS
  while true do
    local shown=false
    for i=1,count do
      if ads[i] then
        show(ads[i])
        shown=true
        os.sleep(SHOW_SECONDS)
      end
      if base and computer.uptime()>=nextRefresh then
        refresh()
        nextRefresh=computer.uptime()+REFRESH_SECONDS
      end
    end
    if not shown then missing(); os.sleep(5) end
  end
end

local success,err=pcall(run)
if stage then
  pcall(function() gpu.setActiveBuffer(0) end)
  pcall(function() gpu.freeBuffer(stage) end)
end
if not success then print(tostring(err)) end
