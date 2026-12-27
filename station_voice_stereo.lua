-- M1 | OpenFM spoken station announcements.
-- station_voice_stereo.lua A       -> run with /home/board.lua, Central
-- station_voice_stereo.lua B       -> run with /home/board_newtown.lua, New Town
-- station_voice_stereo.lua A audio-only / B audio-only -> separate radio computer
-- Upload all four m1_*_stereo.mp3 files to the repository first.
local component=require("component")
local computer=require("computer")
local event=require("event")
local thread=require("thread")
local args={...}
local station=tostring(args[1] or ""):upper()
assert(station=="A" or station=="B",
       "Use: station_voice_stereo.lua A or station_voice_stereo.lua B")
local audioOnly=args[2]=="audio-only"
local BASE="https://cdn.jsdelivr.net/gh/FlappyBirdyi/files-for-minecraft@main/"
local PORT=station=="A" and 123 or 124
local BOARD=station=="A" and "/home/board.lua" or "/home/board_newtown.lua"
local cues={
  arrival={url=BASE.."m1_"..station:lower().."_arrival_stereo.mp3",maxPlay=15},
  departure={url=BASE.."m1_"..station:lower().."_departure_stereo.mp3",maxPlay=9.5}
}
local modem=component.isAvailable("modem") and component.modem or nil
local tunnel=station=="B" and component.isAvailable("tunnel") and component.tunnel or nil
assert(modem or tunnel,"Install a Network Card or connect the station's network")
local radios={}
for a in component.list("openfm_radio") do radios[#radios+1]=a end
assert(#radios==1,"Connect exactly one dedicated OpenFM radio to this computer's component network")
local radio=component.proxy(radios[1])

local function log(message)
  pcall(function()
    local f=io.open("/home/station_voice_stereo.log","a")
    if f then
      f:write(string.format("%.1f %s\n",computer.uptime(),message))
      f:close()
    end
  end)
end
local function call(method,...)
  local fn=radio[method]
  if fn==nil then
    log("OpenFM method unavailable: "..method)
    return false
  end
  local ok,result,msg=pcall(fn,...)
  if not ok or result==false then
    log("OpenFM "..method.." failed: "..tostring(msg or result))
    return false
  end
  return true
end
local pending,playingUntil
local arrived,departed=false,false
local idleSince
local function queue(kind)
  pending=kind
end
local function handle(_,receiver,sender,port,dist,tag,status,value)
  if tag~="M1" then return end
  local viaModem=modem and receiver==modem.address and port==PORT
  local viaTunnel=tunnel and receiver==tunnel.address
  if not (viaModem or viaTunnel) then return end
  local now=computer.uptime()
  if status=="ETA" or status=="WAITING" or status=="LEARNING" then
    -- Wait for repeated idle packets before rearming (filters late duplicates).
    idleSince=idleSince or now
    if now-idleSince>=2 then arrived,departed=false,false end
    return
  end
  idleSince=nil
  if status=="OFFLINE" then
    queue("stop")
    return
  end
  if status=="ARRIVAL" and not arrived then
    arrived=true
    departed=false
    queue("arrival")
  elseif status=="STOP" then
    value=tonumber(value)
    if not value then return end
    if not arrived and value>=35 then
      arrived=true
      queue("arrival")
    end
    -- Door warning starts twelve seconds before scheduled departure.
    if value<=12 and not departed then
      departed=true
      queue("departure")
    end
  elseif status=="DEPARTURE" and not departed then
    -- Fallback if the last seconds of the countdown were missed.
    departed=true
    queue("departure")
  end
end

local function workerLoop()
  while true do
    if pending then
      local kind=pending
      pending=nil
      call("stop")
      playingUntil=nil
      local cue=cues[kind]
      if cue then
        if call("setURL",cue.url) and call("start") then
          log("Playing "..kind)
          playingUntil=computer.uptime()+cue.maxPlay
        end
      end
    elseif playingUntil and computer.uptime()>=playingUntil then
      call("stop")
      playingUntil=nil
    end
    os.sleep(0.15)
  end
end
local opened=false
local listening=false
local worker
local function run()
  if modem then opened=modem.open(PORT)==true end
  listening=event.listen("modem_message",handle)
  assert(listening,"Could not register M1 audio listener")
  worker=thread.create(workerLoop)
  print("M1 OpenFM voice: station "..station)
  print("Radio ready. Arrival / departure announcements enabled.")
  if audioOnly then
    while true do event.pull(1) end
  else
    local f=assert(io.open(BOARD,"r"),"Station board file is missing: "..BOARD)
    f:close()
    dofile(BOARD)
  end
end
local ok,err=pcall(run)
if listening then pcall(event.ignore,"modem_message",handle) end
if worker then pcall(function() worker:kill() end) end
call("stop")
if opened and modem then pcall(modem.close,PORT) end
if not ok then
  log(tostring(err))
  print("M1 voice stopped: "..tostring(err))
end
