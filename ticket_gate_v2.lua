-- M1 METROPOLITAN RAILWAY - Ticket Gate 2.0
-- OpenComputers / OpenOS / Minecraft 1.12.2
local component = require("component")
local computer = require("computer")
local sides = require("sides")
local unicode = require("unicode")

-- Transposer directions are absolute Minecraft world directions.
local INPUT = sides.west
local REFERENCE = sides.north
local USED = sides.east
local RETURN = sides.south

-- Redstone card direction is relative to the computer case.
local DOOR = sides.back
local OPEN_SECONDS = 4
local SCREEN_WIDTH, SCREEN_HEIGHT = 40, 12
local STATION = "CENTRAL STATION"
local TICKET_NAME = "M1 Single Ride"
local REFERENCE_SLOT, CHECK_SLOT = 27, 1
local ERROR_FILE = "/home/ticket_gate_error.log"

local t = component.transposer
local r = component.redstone
local gpu
local width, height
local rows = {}
local screenReady = false
local nextScreenRetry = 0
local accepted = 0
local background = 0x101419
local yellow = 0xFFD34E
local green = 0x56E78B
local red = 0xFF5151
local white = 0xE2E8ED

local function interrupted(err)
  local s = tostring(err):lower()
  return s:find("interrupted", 1, true) or s:find("terminated", 1, true)
end

-- Keep the latest diagnostic on disk, without growing a large log.
local function logError(err)
  pcall(function()
    local f = io.open(ERROR_FILE, "w")
    if not f then return end
    f:write("M1 Ticket Gate 2.0\n")
    f:write("Uptime: ", tostring(computer.uptime()), "\n")
    local ok, energy = pcall(computer.energy)
    if ok then f:write("Energy: ", tostring(energy), "\n") end
    local okMax, maximum = pcall(computer.maxEnergy)
    if okMax then f:write("Maximum energy: ", tostring(maximum), "\n") end
    f:write(tostring(err), "\n")
    f:close()
  end)
end

local function closeGate()
  r.setOutput(DOOR, 0)
end

local function stack(side, slot)
  local item = t.getStackInSlot(side, slot)
  if item and (item.size or 0) > 0 then return item end
end

local function verifyReference()
  local ref = stack(REFERENCE, REFERENCE_SLOT)
  return ref and ref.name == "minecraft:paper" and ref.label == TICKET_NAME
end

local function findItem(side)
  for slot = 1, 27 do
    if stack(side, slot) then return slot end
  end
end

local function moveOne(from, to, sourceSlot, targetSlot)
  if targetSlot then
    return t.transferItem(from, to, 1, sourceSlot, targetSlot) == 1
  end
  for slot = 1, 27 do
    local item = stack(to, slot)
    if not item or item.size < (item.maxSize or 64) then
      if t.transferItem(from, to, 1, sourceSlot, slot) == 1 then
        return true
      end
    end
  end
  return false
end

local function initializeScreen()
  gpu = component.gpu
  local maxW, maxH = gpu.maxResolution()
  local newW = math.min(maxW, SCREEN_WIDTH)
  local newH = math.min(maxH, SCREEN_HEIGHT)
  local oldW, oldH = gpu.getResolution()
  if oldW ~= newW or oldH ~= newH then
    gpu.setResolution(newW, newH)
  end
  width, height = gpu.getResolution()
  assert(width >= 24 and height >= 10, "Screen resolution too small")
  -- Do not repeatedly reset the resolution or clear the display.
  gpu.setBackground(background)
  gpu.setForeground(white)
  gpu.fill(1, 1, width, height, " ")
  rows = {}
  screenReady = true
end

-- Draw just a changed row; no full-screen clears during entry.
local function row(y, text, fg, bg, left)
  if y < 1 or y > height then return end
  text = unicode.sub(tostring(text or ""), 1, width)
  local length = unicode.len(text)
  local padding = left and 0 or math.floor((width-length)/2)
  local line = string.rep(" ", padding) .. text ..
               string.rep(" ", width-length-padding)
  fg, bg = fg or white, bg or background
  local key = line .. ":" .. fg .. ":" .. bg
  if rows[y] == key then return end
  gpu.setBackground(bg)
  gpu.setForeground(fg)
  gpu.set(1, y, line)
  rows[y] = key
end

local function draw(title, detail, color, extra)
  if not screenReady then initializeScreen() end
  row(1, "M1 | METROPOLITAN RAILWAY", 0x101419, yellow, true)
  row(3, STATION, 0xD2D9DF)
  row(5, title, color)
  row(7, detail, white)
  row(8, extra or "", yellow)
  row(height-2, string.rep("-", width), 0x38434D)
  row(height-1, "Accepted this session: " .. accepted, 0xA9B6BF)
end

-- A temporary screen fault must not interrupt a gate cycle.
local function show(title, detail, color, extra)
  if computer.uptime() < nextScreenRetry then return end
  local ok, err = pcall(draw, title, detail, color, extra)
  if not ok then
    if interrupted(err) then error(err, 0) end
    screenReady = false
    nextScreenRetry = computer.uptime() + 2
    logError("Display error: " .. tostring(err))
  end
end

local function beep(freq, duration)
  local ok, err = pcall(computer.beep, freq, duration)
  if not ok and interrupted(err) then error(err, 0) end
end

local function run()
  closeGate()
  show("STARTING", "Checking validator...", yellow)
  for _, side in ipairs({INPUT, REFERENCE, USED, RETURN}) do
    assert(t.getInventorySize(side) == 27,
      "Expected single chest on Transposer side " .. side)
  end

  -- A staged item in slot 1 can be recovered after an interruption.
  for slot = 2, 26 do
    assert(not stack(REFERENCE, slot), "Reference slots 2-26 must be empty")
  end

  local state = "READY"
  local deadline = 0

  while true do
    local now = computer.uptime()

    if state == "OPEN" then
      if now >= deadline then
        closeGate()
        -- Return immediately to the ready state.
        state = "READY"
        show("INSERT TICKET", TICKET_NAME, yellow)
      else
        local remaining = math.max(1, math.ceil(deadline-now))
        show("ACCESS GRANTED", "Please proceed", green,
          "Door closes in " .. remaining .. " s")
      end
      os.sleep(0.15)

    elseif state == "REJECTED" then
      if now >= deadline then
        state = "READY"
        show("INSERT TICKET", TICKET_NAME, yellow)
      else
        show("INVALID TICKET", "Collect your item from return chest", red)
      end
      os.sleep(0.2)

    else
      if not verifyReference() then
        show("GATE OUT OF SERVICE", "Check reference ticket in slot 27", red)
        os.sleep(1)
      else
        local candidate = stack(REFERENCE, CHECK_SLOT)
        if not candidate then
          local slot = findItem(INPUT)
          if slot then
            moveOne(INPUT, REFERENCE, slot, CHECK_SLOT)
            candidate = stack(REFERENCE, CHECK_SLOT)
          end
        end

        if not candidate then
          show("INSERT TICKET", TICKET_NAME, yellow)
          os.sleep(0.5)

        elseif candidate.size ~= 1 then
          show("GATE OUT OF SERVICE", "Clear reference chest slot 1", red)
          os.sleep(1)

        elseif t.compareStacks(REFERENCE, CHECK_SLOT, REFERENCE_SLOT, true) then
          if moveOne(REFERENCE, USED, CHECK_SLOT) then
            accepted = accepted + 1
            r.setOutput(DOOR, 15)
            deadline = computer.uptime() + OPEN_SECONDS
            state = "OPEN"
            show("ACCESS GRANTED", "Please proceed", green,
              "Door closes in " .. OPEN_SECONDS .. " s")
            beep(880, 0.1)
          else
            show("GATE OUT OF SERVICE", "Used-ticket chest full", red)
            os.sleep(1)
          end

        else
          if moveOne(REFERENCE, RETURN, CHECK_SLOT) then
            state = "REJECTED"
            deadline = computer.uptime() + 2
            show("INVALID TICKET", "Collect your item from return chest", red)
            beep(220, 0.18)
          else
            show("GATE OUT OF SERVICE", "Return chest full", red)
            os.sleep(1)
          end
        end
      end
    end
  end
end

-- Recover ordinary software errors, but respect Ctrl+C.
local function supervise()
  while true do
    local ok, err = pcall(run)
    local closed, closeErr = pcall(closeGate)
    if not closed then logError("Cannot close gate: " .. tostring(closeErr)) end
    if ok or interrupted(err) then return end
    logError("Validator error: " .. tostring(err))
    show("GATE OUT OF SERVICE", "Retrying in 5 seconds", red, "Check ticket_gate_error.log")
    os.sleep(5)
  end
end

local ok, err = pcall(supervise)
pcall(closeGate)
if not ok and not interrupted(err) then logError(err) end
-- Keep the last screen instead of clearing it to black.
pcall(function()
  show("CONTROLLER STOPPED", "Restart ticket_gate_v2.lua", yellow)
end)
