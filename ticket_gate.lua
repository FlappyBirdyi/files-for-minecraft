-- M1 METROPOLITAN RAILWAY - Ticket Gate
-- OpenComputers / OpenOS / Minecraft 1.12.2
local component = require("component")
local computer = require("computer")
local sides = require("sides")
local unicode = require("unicode")

-- SETTINGS: Transposer sides are WORLD directions.
local INPUT = sides.west
local REFERENCE = sides.north
local USED = sides.east
local RETURN = sides.south

-- Redstone card sides are relative to the computer case.
local DOOR = sides.back
local OPEN_SECONDS = 4
local STATION = "CENTRAL STATION"
local TICKET_NAME = "M1 Single Ride"
local REFERENCE_SLOT = 27
local CHECK_SLOT = 1

local r = component.redstone
local t = component.transposer
local gpu = component.gpu
local accepted = 0
local width, height
local lastScreen = nil
local lastSeconds = nil

local function closeGate()
  r.setOutput(DOOR, 0)
end

local function stack(side, slot)
  local item = t.getStackInSlot(side, slot)
  if item and (item.size or 0) > 0 then return item end
  return nil
end

local function findItem(side)
  for slot = 1, t.getInventorySize(side) do
    if stack(side, slot) then return slot end
  end
end

local function center(y, message, color)
  if y < 1 or y > height then return end
  message = unicode.sub(message, 1, width)
  gpu.setForeground(color)
  gpu.set(math.max(1, math.floor((width-unicode.len(message))/2)+1), y, message)
end

local function display(title, detail, color, seconds)
  local key = title .. "|" .. detail .. "|" .. accepted
  local h = height
  local countdownY = math.max(5, math.floor(h/2))+3
  if lastScreen == key then
    if seconds ~= lastSeconds and countdownY <= h then
      gpu.setBackground(0x101419)
      gpu.fill(1, countdownY, width, 1, " ")
      if seconds then
        center(countdownY, "Door closes in " .. seconds .. " s", 0xFFD34E)
      end
      lastSeconds = seconds
    end
    return
  end
  lastScreen = key
  lastSeconds = seconds
  gpu.setBackground(0x101419)
  gpu.setForeground(0xFFD34E)
  gpu.fill(1, 1, width, h, " ")
  gpu.setBackground(0xFFD34E)
  gpu.setForeground(0x101419)
  gpu.fill(1, 1, width, 1, " ")
  local header = " M1 | METROPOLITAN RAILWAY "
  gpu.set(1, 1, unicode.sub(header, 1, width))
  gpu.setBackground(0x101419)
  center(3, STATION, 0xD2D9DF)
  local middle = math.max(5, math.floor(h/2))
  center(middle, title, color)
  center(middle+2, detail, 0xE2E8ED)
  if seconds then
    center(middle+3, "Door closes in " .. seconds .. " s", 0xFFD34E)
  end
  if h >= 12 then
    gpu.setForeground(0x38434D)
    gpu.fill(2, h-2, math.max(1,width-2), 1, "-")
    center(h-1, "Accepted this session: " .. accepted, 0xA9B6BF)
  end
end

local function verifyReference()
  local ref = stack(REFERENCE, REFERENCE_SLOT)
  return ref and ref.name == "minecraft:paper" and ref.label == TICKET_NAME
end

-- Returns true only if one item has really been moved.
local function moveOne(from, to, sourceSlot, targetSlot)
  if targetSlot then
    return t.transferItem(from, to, 1, sourceSlot, targetSlot) == 1
  end
  -- Explicit destination slots work with single chests.
  for slot = 1, t.getInventorySize(to) do
    local item = stack(to, slot)
    if not item or item.size < (item.maxSize or 64) then
      if t.transferItem(from, to, 1, sourceSlot, slot) == 1 then
        return true
      end
    end
  end
  return false
end

local function beep(freq, duration)
  pcall(computer.beep, freq, duration)
end

local function grantAccess()
  accepted = accepted + 1
  display("ACCESS GRANTED", "Please proceed", 0x56E78B, OPEN_SECONDS)
  r.setOutput(DOOR, 15)
  local deadline = computer.uptime() + OPEN_SECONDS
  beep(880, 0.10)
  while computer.uptime() < deadline do
    local left = math.max(1, math.ceil(deadline-computer.uptime()))
    display("ACCESS GRANTED", "Please proceed", 0x56E78B, left)
    os.sleep(0.1)
  end
  closeGate()
  display("THANK YOU", "Enjoy your journey!", 0x56E78B)
  os.sleep(0.5)
end

local function run()
  closeGate()
  local maxW, maxH = gpu.maxResolution()
  -- Use the full supported screen resolution.
  gpu.setResolution(maxW, maxH)
  pcall(gpu.setDepth, gpu.maxDepth())
  width, height = gpu.getResolution()
  display("STARTING", "Checking ticket validator...", 0xFFD34E)
  for _, side in ipairs({INPUT, REFERENCE, USED, RETURN}) do
    local n = t.getInventorySize(side)
    assert(n == 27, "Expected single chest on Transposer side " .. side)
  end
  assert(verifyReference(), "Put original M1 Single Ride ticket in reference slot 27")
  for slot = 2, 26 do
    assert(not stack(REFERENCE, slot), "Reference chest slots 2-26 must be empty")
  end

  while true do
    closeGate()
    if not verifyReference() then
      display("GATE OUT OF SERVICE", "Reference ticket missing or incorrect", 0xFF5151)
      os.sleep(1)
    else
      -- A pending item remains in slot 1 after a full chest or interruption.
      local candidate = stack(REFERENCE, CHECK_SLOT)
      if not candidate then
        local slot = findItem(INPUT)
        if slot then
          moveOne(INPUT, REFERENCE, slot, CHECK_SLOT)
          candidate = stack(REFERENCE, CHECK_SLOT)
        end
      end

      if not candidate then
        display("INSERT TICKET", "M1 Single Ride", 0xFFD34E)
        os.sleep(0.3)
      elseif candidate.size ~= 1 then
        -- The staging slot should never receive more than a single item.
        display("GATE OUT OF SERVICE", "Clear reference chest slot 1", 0xFF5151)
        os.sleep(1)
      else
        local genuine = t.compareStacks(REFERENCE, CHECK_SLOT, REFERENCE_SLOT, true)
        if genuine then
          -- A door opening is allowed only after successful ticket collection.
          if moveOne(REFERENCE, USED, CHECK_SLOT) then
            grantAccess()
          else
            display("GATE OUT OF SERVICE", "Used-ticket chest full", 0xFF5151)
            os.sleep(1)
          end
        else
          if moveOne(REFERENCE, RETURN, CHECK_SLOT) then
            display("INVALID TICKET", "Collect your item from the return chest", 0xFF5151)
            beep(220, 0.18)
            os.sleep(2)
          else
            display("GATE OUT OF SERVICE", "Return chest full", 0xFF5151)
            os.sleep(1)
          end
        end
      end
    end
  end
end

-- Always try to close the gate after Ctrl+C or a software error.
local ok, err = pcall(run)
pcall(closeGate)
pcall(function()
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  require("term").clear()
end)
if not ok then print("Ticket gate stopped: " .. tostring(err)) end
