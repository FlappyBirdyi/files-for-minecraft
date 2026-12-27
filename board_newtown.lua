-- M1 | NEW TOWN STATION | Premium LED platform display
-- Compatible with metro_m1.lua: wireless port 124 or paired Linked Card.
local component=require("component")
local computer=require("computer")
local event=require("event")
local thread=require("thread")
local gpu=component.gpu
local modem=component.isAvailable("modem") and component.modem or nil
local tunnel=component.isAvailable("tunnel") and component.tunnel or nil

local PORT=124
local STATION_NAME="NEW TOWN STATION"
local WAIT_TIME=40
local TIMEOUT=10
local FPS=5
local SOUND_ENABLED=true

assert(modem or tunnel,"Install a Network Card or a Linked Card")
if modem then modem.open(PORT) end

-- Screen and palette. Use the full available resolution.
local w,h=gpu.maxResolution()
gpu.setDepth(gpu.maxDepth())
gpu.setResolution(w,h)
local BLACK=0x080808
local GOLD=0xFFCC00
local WHITE=0xFFE9A0
local DIM=0xA28D42
local DARK=0x302800
local RED=0xFF3333
local GREY=0x777777
local GREEN=0x80C878
local styles={
  {WHITE,BLACK}, {GOLD,BLACK}, {DIM,BLACK}, {RED,BLACK},
  {GREY,BLACK}, {BLACK,GOLD}, {GOLD,GOLD}, {DARK,DARK},
  {RED,RED}, {GREEN,BLACK}, {WHITE,0x151515}
}
local NORMAL,GOLD_TEXT,DIM_TEXT,RED_TEXT,GREY_TEXT,LOGO,GOLD_PIX,
      DARK_PIX,RED_PIX,GREEN_TEXT,PANEL=1,2,3,4,5,6,7,8,9,10,11

-- Partial redraw: unchanged characters are never written to the GPU.
local prev,frame={},{}
local lastFG,lastBG
local blank=NORMAL*256+32
gpu.setForeground(WHITE)
gpu.setBackground(BLACK)
gpu.fill(1,1,w,h," ")
lastFG,lastBG=WHITE,BLACK
for i=1,w*h do prev[i]=blank end

local function begin()
  for i=1,w*h do frame[i]=blank end
end
local function put(x,y,str,style)
  x,y=math.floor(x),math.floor(y)
  if y<1 or y>h or x>w then return end
  if x<1 then str=str:sub(2-x);x=1 end
  str=str:sub(1,w-x+1)
  local base=style*256
  local p=(y-1)*w+x-1
  for i=1,#str do frame[p+i]=base+str:byte(i) end
end
local function fill(x,y,ww,hh,style)
  if ww<=0 or hh<=0 then return end
  local s=string.rep(" ",math.floor(ww))
  for j=0,math.floor(hh)-1 do put(x,y+j,s,style) end
end
local function center(y,s,style)
  put(math.floor((w-#s)/2)+1,y,s,style)
end
local function flush()
  for y=1,h do
    local x=1
    local offset=(y-1)*w
    while x<=w do
      local p=offset+x
      if frame[p]==prev[p] then x=x+1 else
        local first=x
        local style=math.floor(frame[p]/256)
        local chars={}
        repeat
          local j=offset+x
          chars[#chars+1]=string.char(frame[j]%256)
          prev[j]=frame[j]
          x=x+1
        until x>w or frame[offset+x]==prev[offset+x] or
          math.floor(frame[offset+x]/256)~=style
        local fg,bg=styles[style][1],styles[style][2]
        if fg~=lastFG then gpu.setForeground(fg);lastFG=fg end
        if bg~=lastBG then gpu.setBackground(bg);lastBG=bg end
        gpu.set(first,y,table.concat(chars))
      end
    end
  end
end

-- Crisp scalable digital numerals.
local digits={
  ["0"]={"01110","11011","11011","11011","11011","11011","01110"},
  ["1"]={"00100","01100","00100","00100","00100","00100","01110"},
  ["2"]={"01110","11011","00011","00110","01100","11000","11111"},
  ["3"]={"11110","00011","00011","01110","00011","00011","11110"},
  ["4"]={"11011","11011","11011","11111","00011","00011","00011"},
  ["5"]={"11111","11000","11000","11110","00011","00011","11110"},
  ["6"]={"01110","11000","11000","11110","11011","11011","01110"},
  ["7"]={"11111","00011","00011","00110","00110","01100","01100"},
  ["8"]={"01110","11011","11011","01110","11011","11011","01110"},
  ["9"]={"01110","11011","11011","01111","00011","00011","01110"},
  [":"]={"000","010","010","000","010","010","000"},
  ["-"]={"00000","00000","00000","11111","00000","00000","00000"}
}
local function glyphWidth(s)
  local n=0
  for i=1,#s do n=n+#digits[s:sub(i,i)][1]+1 end
  return n-1
end
local function drawClock(s,x,y,sx,sy,style)
  for i=1,#s do
    local g=digits[s:sub(i,i)]
    for row,line in ipairs(g) do
      for col=1,#line do
        if line:sub(col,col)=="1" then
          fill(x+(col-1)*sx,y+(row-1)*sy,sx,sy,style)
        end
      end
    end
    x=x+(#g[1]+1)*sx
  end
end

local trainArt={
  "00000111111100000",
  "00011111111111000",
  "00110000000001100",
  "01100111111100110",
  "01001111111110010",
  "01001111111110010",
  "01001111111110010",
  "01001111111110010",
  "01000000000000010",
  "01000011111000010",
  "01000000000000010",
  "01100000000000110",
  "01101100000110110",
  "01101100000110110",
  "00111111111111100",
  "00001111111110000",
  "00011000000011000",
  "00110000000001100"
}
local function drawTrain(x,y,sx,sy,style)
  for row,line in ipairs(trainArt) do
    for col=1,#line do
      if line:sub(col,col)=="1" then
        fill(x+(col-1)*sx,y+(row-1)*sy,sx,sy,style)
      end
    end
  end
end

local melodies={
  ARRIVAL={{523,.18},{659,.18},{784,.18},{1047,.35}},
  STOP={{784,.20},{659,.20},{523,.40}},
  WARN10={{880,.20},{880,.20}},
  WARN5={{1100,.15},{1100,.15},{1100,.15}},
  DEPARTURE={{1200,.18},{800,.18},{1200,.35}},
  OFFLINE={{300,.25},{200,.35}},
  ONLINE={{659,.15},{880,.20}}
}
local sounds={}
local function sound(name)
  if SOUND_ENABLED and #sounds<12 then sounds[#sounds+1]=name end
end
local audioThread
if SOUND_ENABLED then
  audioThread=thread.create(function()
    while true do
      local name=table.remove(sounds,1)
      if name then
        for _,n in ipairs(melodies[name] or {}) do
          pcall(computer.beep,n[1],n[2])
          os.sleep(.08)
        end
      else os.sleep(.1) end
    end
  end)
end

local valid={WAITING=true,LEARNING=true,ETA=true,ARRIVAL=true,
             STOP=true,DEPARTURE=true,OFFLINE=true}
local state="WAITING"
local value=0
local packetAt=computer.uptime()
local lastSignal=nil
local online=false
local warned10,warned5=false,false
local etaMax=0

local function receive(status,v,now)
  if not valid[status] then return end
  v=tonumber(v) or 0
  v=math.max(0,v)
  if status=="OFFLINE" then
    if online then sound("OFFLINE") end
    online=false
    state="OFFLINE"
    return
  end
  if not online then sound("ONLINE") end
  online=true
  lastSignal=now
  if status~=state then
    if status=="ARRIVAL" or status=="STOP" or status=="DEPARTURE" then
      sound(status)
    end
    if status=="STOP" then warned10,warned5=false,false end
    if status=="ETA" then etaMax=math.max(1,v) end
  end
  if status=="ETA" then etaMax=math.max(etaMax,v,1) end
  state,value,packetAt=status,v,now
  if state=="STOP" then
    -- Do not repeat warning sounds when receiving duplicate heartbeats.
    if value<=5 then
      warned10=true
      if not warned5 then sound("WARN5");warned5=true end
    elseif value<=10 and not warned10 then
      sound("WARN10");warned10=true
    end
  end
end
local function displayedSeconds(now)
  -- Interpolate between controller packets, without blocking the renderer.
  return math.max(0,math.ceil(value-(now-packetAt)))
end
local function timeText(s)
  s=math.min(5999,math.max(0,s))
  return string.format("%02d:%02d",math.floor(s/60),s%60)
end
local labels={
  WAITING="WAITING FOR TRAIN", LEARNING="ESTIMATING ARRIVAL",
  ETA="NEXT TRAIN IN", ARRIVAL="TRAIN APPROACHING",
  STOP="DEPARTURE IN", DEPARTURE="TRAIN DEPARTING",
  OFFLINE="CONNECTION LOST"
}
local function progress(now)
  if state=="STOP" then
    return math.max(0,math.min(1,(value-(now-packetAt))/WAIT_TIME))
  elseif state=="ETA" then
    return math.max(0,math.min(1,1-(value-(now-packetAt))/math.max(etaMax,1)))
  elseif state=="ARRIVAL" or state=="DEPARTURE" then
    return 1
  end
end
local function drawBar(y,now,urgent)
  local left=3
  local width=math.max(1,w-4)
  local count=math.min(30,math.max(1,math.floor(width/3)))
  local seg=math.max(1,math.floor(width/count)-1)
  left=math.floor((w-(count*(seg+1)-1))/2)+1
  local p=progress(now)
  local marker=math.floor(now*4)%count+1
  for i=1,count do
    local lit=(p and i<=math.floor(p*count+0.5)) or
      (not p and online and (i==marker or i==marker-1))
    fill(left+(i-1)*(seg+1),y,seg,h>=30 and 2 or 1,
      lit and (urgent and RED_PIX or GOLD_PIX) or DARK_PIX)
  end
end
local function render(now)
  begin()
  local s=displayedSeconds(now)
  local timed=state=="ETA" or state=="STOP"
  local urgent=state=="STOP" and s<=5
  local color=urgent and RED_TEXT or GOLD_TEXT
  local pixels=urgent and RED_PIX or GOLD_PIX
  local clock=timed and timeText(s) or "--:--"

  if w<38 or h<16 then
    center(1,"M1  NEW TOWN",GOLD_TEXT)
    center(math.max(2,math.floor(h/2)-1),labels[state],color)
    center(math.max(3,math.floor(h/2)+1),clock,color)
    if h>=6 then center(h,online and "ONLINE" or "NO SIGNAL",DIM_TEXT) end
    flush()
    return
  end

  -- Header and footer.
  fill(2,2,7,3,LOGO)
  put(4,3,"M1",LOGO)
  put(11,2,STATION_NAME,GOLD_TEXT)
  put(11,3,"METROPOLITAN RAILWAY",DIM_TEXT)
  if w>=65 then
    local line=online and "SYSTEM ONLINE" or "NO SIGNAL"
    put(w-#line-1,2,line,online and GREEN_TEXT or RED_TEXT)
  end
  fill(2,5,w-2,1,DARK_PIX)
  local statusY=math.max(7,math.floor(h*.20))
  center(statusY,labels[state],color)
  local barY=h-4
  local iconWidth=0
  local iconXScale,iconYScale=1,1
  if w>=105 and h>=31 then
    iconXScale= w>=145 and 2 or 1
    iconWidth=17*iconXScale+7
  end
  local availableWidth=w-iconWidth-8
  local availableHeight=barY-statusY-3
  local sx=math.max(1,math.min(5,math.floor(availableWidth/glyphWidth(clock))))
  local sy=math.max(1,math.min(4,math.floor(availableHeight/7)))
  sx=math.max(1,math.min(sx,sy*2))
  local clockH=7*sy
  local clockY=statusY+2+math.max(0,math.floor((availableHeight-clockH)/2))
  if availableHeight>=7 and availableWidth>=glyphWidth(clock) then
    local clockX=math.floor((w-iconWidth-glyphWidth(clock)*sx)/2)+1
    drawClock(clock,clockX,clockY,sx,sy,pixels)
    if iconWidth>0 then
      local iy=statusY+2+math.max(0,math.floor((availableHeight-18)/2))
      drawTrain(w-iconWidth+4,iy,iconXScale,iconYScale,GOLD_PIX)
    end
  else
    center(math.floor((statusY+barY)/2),clock,color)
  end
  drawBar(barY,now,urgent)
  local footer=state=="STOP" and "PLEASE STAND CLEAR OF THE DOORS" or
    state=="ARRIVAL" and "STAND BEHIND THE PLATFORM EDGE" or
    state=="DEPARTURE" and "NEXT STOP: CENTRAL STATION" or
    state=="OFFLINE" and "SERVICE INFORMATION UNAVAILABLE" or
    "M1  |  DIRECTION: CENTRAL STATION"
  center(h-1,footer,DIM_TEXT)
  if w<65 and h>=18 then
    center(h,online and "SYSTEM ONLINE" or "NO SIGNAL",
      online and GREEN_TEXT or RED_TEXT)
  end
  flush()
end

local function main()
  local nextFrame=0
  while true do
    local now=computer.uptime()
    local timeout=math.max(0,nextFrame-now)
    local e,receiver,sender,port,dist,tag,newStatus,newValue =
      event.pull(timeout,"modem_message")
    now=computer.uptime()
    if e and tag=="M1" then
      local viaModem=modem and receiver==modem.address and port==PORT
      local viaTunnel=tunnel and receiver==tunnel.address
      if viaModem or viaTunnel then receive(newStatus,newValue,now) end
    end
    if online and lastSignal and now-lastSignal>TIMEOUT then
      online=false
      state="OFFLINE"
      sound("OFFLINE")
    end
    if now>=nextFrame then
      render(now)
      nextFrame=now+1/FPS
    end
  end
end
local ok,err=pcall(main)
if audioThread then pcall(function() audioThread:kill() end) end
if modem then pcall(modem.close,PORT) end
gpu.setBackground(BLACK)
gpu.setForeground(WHITE)
if not ok then print("Board stopped: "..tostring(err)) end
