-- M1 v2 + Central OpenFM voice | all original driving settings retained.
-- Start with a stopped train at a platform: metro_m1_voice.lua A / B
local component = require("component")
local computer = require("computer")

-- CONFIGURATION
local stations = {
  {name="Central Station",  x=1347.748,       z=-1845.728,       port=123},
  {name="New Town Station", x=982.87207061142,z=-1486.6133414528,port=124}
}
-- Speeds in km/h; distances in horizontal world blocks.
local TARGET_SPEED = 65
local APPROACH_DISTANCE = 260
local CRAWL_ZONE = 24
local CRAWL_SPEED = 8
local PROFILE_DECEL = 0.65  -- nominal approach deceleration, blocks/s^2
local BRAKE_DECEL = 0.80    -- conservative initial full-brake estimate
local REACTION_TIME = 0.8
local STOP_TRIGGER = 4
local STOP_TOLERANCE = 6
local START_RADIUS = 25
local ARRIVAL_ZONE = 45
local WAIT_TIME = 40
local LOOP_TIME = 0.4
local DEPARTURE_BANNER = 5
-- Fresh estimates for the faster service; old controller data is untouched.
local ETA_FILE = "/home/metro_m1_v2_times.txt"

local train = component.ir_remote_control
local modem = component.modem
-- Optional pair of Linked Cards: controller -> New Town.
local tunnel = component.isAvailable("tunnel") and component.tunnel or nil

local other = function(i) return 3-i end
local function distance(x,z,i)
  local s = stations[i]
  return math.sqrt((x-s.x)^2 + (z-s.z)^2)
end
local function position()
  local x,y,z = train.getPos()
  assert(type(x)=="number" and type(z)=="number",
         "Train position unavailable - check radio and loaded chunks")
  return x,z
end

-- Travel times, excluding dwell time, learned separately for each direction.
local travel = {}
do
  local f = io.open(ETA_FILE,"r")
  if f then
    for line in f:lines() do
      local i,t=line:match("^([12])=([%d%.]+)$")
      t=tonumber(t)
      if i and t and t>0 then travel[tonumber(i)]=t end
    end
    f:close()
  end
end
local function remember(from,seconds)
  if seconds<3 or seconds~=seconds then return end
  -- Smooth fluctuations in tick rate across journeys.
  travel[from] = travel[from] and
    (travel[from]*0.7+seconds*0.3) or seconds
  local f=io.open(ETA_FILE,"w")
  if f then
    for i=1,2 do
      if travel[i] then f:write(string.format("%d=%.2f\n",i,travel[i])) end
    end
    f:close()
  else
    print("Warning: could not save travel times")
  end
  print(string.format("Learned %s -> %s: %.0f s",
    stations[from].name,stations[other(from)].name,travel[from]))
end

-- Keep the existing Central Station board protocol.
-- New Town can receive port 124 or its own paired Linked Card.
local warned = {}
local function safeSend(key,fn,...)
  local ok,result = pcall(fn,...)
  if not ok or result==false then
    if not warned[key] then
      print("Communication warning: "..key.." "..tostring(result))
      warned[key]=true
    end
  else
    warned[key]=nil
  end
end
-- Local Central Station OpenFM announcer. The New Town display receives
-- the existing port 124 / Linked Card messages and uses its own radio.
-- Audio is optional. Failure must not stop train control.
local voice = {}
do
  local BASE="https://cdn.jsdelivr.net/gh/FlappyBirdyi/files-for-minecraft@main/"
  local cues={
    arrival={url=BASE.."m1_a_arrival_stereo.mp3",maxPlay=15},
    departure={url=BASE.."m1_a_departure_stereo.mp3",maxPlay=9.5}
  }
  local radio,worker,pending,playingUntil
  local arrived,departed=false,false
  local idleSince
  local warning={}
  local function warn(key,msg)
    if not warning[key] then
      warning[key]=true
      print("M1 audio: "..tostring(msg))
    end
  end
  local function call(method,...)
    if not radio then return false end
    local ok,result,msg=pcall(function(...)
      return radio[method](...)
    end,...)
    if not ok or result==false then
      warn(method,"radio "..method.." failed: "..tostring(msg or result))
      return false
    end
    warning[method]=nil
    return true
  end
  local function loop()
    while true do
      if pending then
        local kind=pending
        pending=nil
        call("stop")
        playingUntil=nil
        local cue=cues[kind]
        if cue and call("setURL",cue.url) and call("start") then
          playingUntil=computer.uptime()+cue.maxPlay
          print("M1 Central voice: "..kind)
        end
      elseif playingUntil and computer.uptime()>=playingUntil then
        call("stop")
        playingUntil=nil
      end
      os.sleep(0.15)
    end
  end
  function voice.start()
    local radios={}
    for address in component.list("openfm_radio") do
      radios[#radios+1]=address
    end
    if #radios~=1 then
      print("M1 audio disabled: connect exactly one Central OpenFM radio")
      return
    end
    radio=component.proxy(radios[1])
    local thread=require("thread")
    worker=thread.create(loop)
    print("Central Station voice enabled")
  end
  function voice.update(i,status,value)
    if i~=1 or not worker then return end
    local now=computer.uptime()
    if status=="ETA" or status=="WAITING" or status=="LEARNING" then
      idleSince=idleSince or now
      if now-idleSince>=2 then arrived,departed=false,false end
      return
    end
    idleSince=nil
    if status=="OFFLINE" then
      pending="stop"
    elseif status=="ARRIVAL" and not arrived then
      arrived=true
      departed=false
      pending="arrival"
    elseif status=="STOP" then
      value=tonumber(value)
      if not value then return end
      if not arrived and value>=35 then
        arrived=true
        pending="arrival"
      end
      if value<=12 and not departed then
        departed=true
        pending="departure"
      end
    elseif status=="DEPARTURE" and not departed then
      departed=true
      pending="departure"
    end
  end
  function voice.stop()
    if worker then pcall(function() worker:kill() end) end
    worker=nil
    if radio then call("stop") end
  end
end

local function send(i,status,value)
  value=math.max(0,math.ceil(value or 0))
  -- Only enqueue audio; all radio operations run in the background.
  pcall(voice.update,i,status,value)
  safeSend("port "..stations[i].port,modem.broadcast,
    stations[i].port,"M1",status,value)
  if i==2 and tunnel then
    safeSend("Linked Card",tunnel.send,"M1",status,value)
  end
end

local throttle=0
local function control(t,b)
  t=math.max(0,math.min(1,t))
  b=math.max(0,math.min(1,b))
  -- Refresh both commands on every control cycle: a single missed
  -- command must not remain cached as if it had succeeded.
  if b>0 then
    train.setThrottle(0)
    train.setBrake(b)
    throttle=0
  else
    train.setBrake(0)
    train.setThrottle(t)
    throttle=t
  end
end
local function stopTrain()
  control(0,1)
end
local function approachSpeed(d)
  if d<=CRAWL_ZONE then return CRAWL_SPEED end
  local crawl=CRAWL_SPEED/3.6
  -- Distance-based speed envelope; the target falls continuously.
  local v=math.sqrt(crawl*crawl+2*PROFILE_DECEL*(d-CRAWL_ZONE))
  return math.min(TARGET_SPEED,v*3.6)
end
local function brakeNeeded(speed,dt)
  local v=speed/3.6
  return math.max(STOP_TRIGGER,
    v*v/(2*BRAKE_DECEL)+v*math.max(REACTION_TIME,math.min(dt,2))+1)
end
local function regulate(speed,desired,approaching)
  local err=desired-speed
  if approaching and err< -1.0 then
    -- Brake actively as the speed envelope decreases.
    control(0,math.min(1,0.12+(-err)*0.10))
  elseif err< -1.0 then
    control(0,math.min(0.50,math.max(0.08,-err*0.06)))
  elseif err>0.8 then
    -- Reduce permitted power before reaching the target to limit overshoot.
    local limit=math.min(1,0.12+err*0.08)
    control(math.min(limit,throttle+math.min(0.07,math.max(0.012,err*0.012))),0)
  else
    control(math.min(throttle,0.10),0)
  end
end

local args={...}
local target,phase,stopUntil
local departedFrom,departedAt,departureBannerUntil
local stillSince,stillSamples=nil,0
local closest,passed,initialStop
local targetDistance=math.huge
local function resetStill()
  stillSince,stillSamples=nil,0
end
local function remainingLeg(now)
  if departedFrom and departedAt and travel[departedFrom] then
    return math.max(0,travel[departedFrom]-(now-departedAt))
  end
end
local function eta(i,seconds)
  if seconds then send(i,"ETA",seconds)
  else send(i,"LEARNING",0) end
end
local function broadcast(now)
  local nextAfter=other(target)
  if phase=="STOP" then
    local remaining=math.max(0,math.min(WAIT_TIME,stopUntil-now))
    send(target,"STOP",remaining)
    eta(nextAfter,travel[target] and remaining+travel[target])
  elseif phase=="BRAKE" or (phase=="APPROACH" and targetDistance<=ARRIVAL_ZONE) then
    send(target,"ARRIVAL",0)
    local r=remainingLeg(now)
    -- Only predict the following visit when both legs are known.
    eta(nextAfter,r and travel[target] and r+WAIT_TIME+travel[target])
  else
    local r=remainingLeg(now)
    eta(target,r)
    if departedFrom==nextAfter and departureBannerUntil and
        now<departureBannerUntil then
      send(nextAfter,"DEPARTURE",0)
    else
      eta(nextAfter,r and travel[target] and r+WAIT_TIME+travel[target])
    end
  end
end

local function announceArrival(now,d)
  print(string.format("Arrived: %s | stop error: %.1f blocks",
    stations[target].name,d))
  if d>STOP_TOLERANCE then
    print("WARNING: outside platform tolerance; check position and braking.")
  end
  if departedFrom==other(target) and departedAt then
    remember(departedFrom,now-departedAt)
  end
  phase="STOP"
  stopUntil=now+WAIT_TIME
end

local function run()
  local x,z=position()
  local dA,dB=distance(x,z,1),distance(x,z,2)
  local arg=tostring(args[1] or ""):upper()
  if arg=="A" or arg=="1" then target=1
  elseif arg=="B" or arg=="2" then target=2
  elseif arg=="" and math.min(dA,dB)<=START_RADIUS then
    target=dA<=dB and 1 or 2
  else
    error("Start near a station, or specify the next stop: metro_m1_voice.lua A / B")
  end
  print("M1 v2 | precision approach | "..TARGET_SPEED.." km/h")
  print("Next stop: "..stations[target].name)
  targetDistance=distance(x,z,target)
  closest=targetDistance
  passed=false
  initialStop=targetDistance<=START_RADIUS
  if initialStop then
    phase="BRAKE"
    stopTrain()
  else
    phase=targetDistance<=APPROACH_DISTANCE and "APPROACH" or "DRIVE"
    control(0,0)
  end
  local oldX,oldZ=x,z
  local oldTime=computer.uptime()
  local lastBroadcast=-math.huge
  local lastPrint=-math.huge
  local previousPhase=nil
  while true do
    os.sleep(LOOP_TIME)
    local now=computer.uptime()
    x,z=position()
    local dt=math.max(0.01,now-oldTime)
    local speed=math.sqrt((x-oldX)^2+(z-oldZ)^2)/dt*3.6
    oldX,oldZ,oldTime=x,z,now
    local d=distance(x,z,target)
    targetDistance=d
    -- Once a terminal is passed, do not reverse automatically on a loop.
    if phase=="APPROACH" or phase=="BRAKE" then
      closest=math.min(closest,d)
      if not passed and closest<=CRAWL_ZONE and d>closest+4 then
        passed=true
        print("WARNING: passed near station marker; applying full brake")
      end
    end
    if phase=="DRIVE" and
      (d<=APPROACH_DISTANCE or d<=brakeNeeded(speed,dt)+20) then
      phase="APPROACH"
      closest=d
      print("Slow approach: "..stations[target].name)
    end

    local desired=TARGET_SPEED
    if phase=="APPROACH" then
      desired=approachSpeed(d)
      local fullBrakeDistance=brakeNeeded(speed,dt)
      if passed or d<=STOP_TRIGGER or
        (d<=CRAWL_ZONE and speed>=1.0 and d<=fullBrakeDistance) then
        phase="BRAKE"
        initialStop=false
        resetStill()
        stopTrain()
        print(string.format("Final brake: %.1f km/h | %.1f blocks",speed,d))
      elseif speed>CRAWL_SPEED+1 and d<=fullBrakeDistance then
        -- If running too fast, brake fully but do not declare a station stop
        -- merely because the train became stationary farther up the line.
        control(0,1)
      else
        regulate(speed,desired,true)
      end
    elseif phase=="BRAKE" then
      desired=0
      stopTrain()
      if speed<0.5 then
        stillSince=stillSince or now
        stillSamples=stillSamples+1
      else
        resetStill()
      end
      if stillSince and now-stillSince>=1.6 and stillSamples>=4 then
        if d<=STOP_TOLERANCE or passed or initialStop then
          announceArrival(now,d)
        else
          -- A premature stop is not a station arrival. Creep forward again;
          -- keep the same target and do not start the passenger countdown.
          print(string.format("Stopped short (%.1f blocks); creeping forward",d))
          phase="APPROACH"
          resetStill()
          regulate(speed,math.min(CRAWL_SPEED,approachSpeed(d)),true)
        end
      end
    elseif phase=="STOP" then
      desired=0
      stopTrain()
      if now>=stopUntil then
        local from=target
        departedFrom,departedAt=from,now
        departureBannerUntil=now+DEPARTURE_BANNER
        target=other(from)
        targetDistance=distance(x,z,target)
        closest=targetDistance
        passed=false
        initialStop=false
        resetStill()
        phase="DRIVE"
        control(0.25,0)
        print("Departing: "..stations[from].name)
        print("Next stop: "..stations[target].name)
      end
    else
      regulate(speed,TARGET_SPEED,false)
    end
    if phase~=previousPhase or now-lastBroadcast>=1 then
      broadcast(now)
      lastBroadcast=now
      previousPhase=phase
    end
    if now-lastPrint>=1 then
      if phase=="STOP" then
        print(string.format("%s | Departure in %d s",
          stations[target].name,math.max(0,math.min(WAIT_TIME,math.ceil(stopUntil-now)))))
      else
        print(string.format("%s | %s | %.1f/%.0f km/h | Dist: %.0f m",
          stations[target].name,phase,speed,desired,distance(x,z,target)))
      end
      lastPrint=now
    end
  end
end

local audioOK,audioErr=pcall(voice.start)
if not audioOK then print("Central audio disabled: "..tostring(audioErr)) end
local ok,err=pcall(run)
pcall(train.setThrottle,0)
pcall(train.setBrake,1)
pcall(send,1,"OFFLINE",0)
pcall(send,2,"OFFLINE",0)
pcall(voice.stop)
if not ok then print("ERROR: "..tostring(err)) end
print("Controller stopped")
