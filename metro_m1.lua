-- M1 | Two-terminal train controller for OpenComputers / Immersive Railroading.
-- Start at a stopped train at A or B: metro_m1.lua A / metro_m1.lua B
local component = require("component")
local computer = require("computer")

-- CONFIGURATION
local stations = {
  {name="Central Station",  x=1347.748,       z=-1845.728,       port=123},
  {name="New Town Station", x=982.87207061142,z=-1486.6133414528,port=124}
}
local TARGET_SPEED = 35
local BRAKE_DISTANCE = 35
local WAIT_TIME = 40
local LOOP_TIME = 0.5
local DEPARTURE_BANNER = 5
local ETA_FILE = "/home/metro_m1_times.txt"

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
local function send(i,status,value)
  value=math.max(0,math.ceil(value or 0))
  safeSend("port "..stations[i].port,modem.broadcast,
    stations[i].port,"M1",status,value)
  if i==2 and tunnel then
    safeSend("Linked Card",tunnel.send,"M1",status,value)
  end
end

local throttle=0
local commandedBrake=nil
local commandedThrottle=nil
local function control(t,b)
  t=math.max(0,math.min(1,t))
  b=math.max(0,math.min(1,b))
  -- Always cut power before applying brakes.
  if commandedThrottle~=t then
    train.setThrottle(t)
    commandedThrottle=t
  end
  if commandedBrake~=b then
    train.setBrake(b)
    commandedBrake=b
  end
  throttle=t
end
local function stopTrain()
  control(0,1)
end
local function cruise(speed)
  local err=TARGET_SPEED-speed
  if err>1.5 then
    control(throttle+math.min(0.05,math.max(0.015,err*0.006)),0)
  elseif err< -1.5 then
    local nextThrottle=math.max(0,throttle-0.15)
    control(nextThrottle,nextThrottle==0 and
      math.min(0.30,math.max(0.08,-err/30)) or 0)
  else
    control(throttle,0)
  end
end

local args={...}
local target,phase,stopUntil
local departedFrom,departedAt,departureBannerUntil
local stationary=0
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
    local remaining=math.max(0,stopUntil-now)
    send(target,"STOP",remaining)
    eta(nextAfter,travel[target] and remaining+travel[target])
  elseif phase=="BRAKE" then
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

local function run()
  local x,z=position()
  local dA,dB=distance(x,z,1),distance(x,z,2)
  local arg=tostring(args[1] or ""):upper()
  if arg=="A" or arg=="1" then target=1
  elseif arg=="B" or arg=="2" then target=2
  elseif arg=="" and math.min(dA,dB)<=BRAKE_DISTANCE then
    target=dA<=dB and 1 or 2
  else
    error("Start near a station, or specify the next stop: metro_m1.lua A / B")
  end
  print("M1 automatic railway | A <-> B")
  print("Next stop: "..stations[target].name)
  phase="DRIVE"
  if distance(x,z,target)<=BRAKE_DISTANCE then
    phase="BRAKE"
    stopTrain()
  else
    -- Explicit A/B selects the next station on the current travel direction.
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
    if phase=="DRIVE" and d<=BRAKE_DISTANCE then
      phase="BRAKE"
      stationary=0
      print("Braking: "..stations[target].name)
    end
    if phase=="BRAKE" then
      stopTrain()
      if speed<0.5 then stationary=stationary+1
      else stationary=0 end
      if stationary>=4 then
        print("Arrived: "..stations[target].name)
        if departedFrom==other(target) and departedAt then
          remember(departedFrom,now-departedAt)
        end
        phase="STOP"
        stopUntil=now+WAIT_TIME
      end
    elseif phase=="STOP" then
      stopTrain()
      if now>=stopUntil then
        local from=target
        departedFrom,departedAt=from,now
        departureBannerUntil=now+DEPARTURE_BANNER
        target=other(from)
        stationary=0
        phase="DRIVE"
        -- Release brake before giving power.
        train.setBrake(0)
        commandedBrake=0
        control(0.25,0)
        print("Departing: "..stations[from].name)
        print("Next stop: "..stations[target].name)
      end
    else
      cruise(speed)
    end
    if phase~=previousPhase or now-lastBroadcast>=1 then
      broadcast(now)
      lastBroadcast=now
      previousPhase=phase
    end
    if now-lastPrint>=1 then
      if phase=="STOP" then
        print(string.format("%s | Departure in %d s",
          stations[target].name,math.max(0,math.ceil(stopUntil-now))))
      else
        print(string.format("%s | %.1f km/h | Dist: %.0f m",
          stations[target].name,speed,distance(x,z,target)))
      end
      lastPrint=now
    end
  end
end

local ok,err=pcall(run)
pcall(train.setThrottle,0)
pcall(train.setBrake,1)
pcall(send,1,"OFFLINE",0)
pcall(send,2,"OFFLINE",0)
if not ok then print("ERROR: "..tostring(err)) end
print("Controller stopped")
