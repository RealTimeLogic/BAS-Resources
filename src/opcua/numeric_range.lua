local const = require("opcua.const")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")

local Type = const.VariantType

local M = {}

local function invalid()
  return nil, status.BadIndexRangeInvalid
end

-- Format: "index" or "lower:upper", with dimensions separated by commas.
function M.parse(value)
  if value == nil or value == "" then
    return nil, status.Good
  end
  if type(value) ~= "string" then
    return invalid()
  end

  local result = {}
  for text in (value..","):gmatch("(.-),") do
    local lower, upper
    lower = tonumber(text:match("^(%d+)$"))
    upper = lower
    if not lower then
      lower, upper = text:match("^(%d+):(%d+)$")
      lower = tonumber(lower)
      upper = tonumber(upper)
      if not lower or not upper or upper <= lower then
        return invalid()
      end
    end

    result[#result + 1] = {lower = lower, upper = upper}
  end
  return result, status.Good
end

local function slice(value, range)
  if type(value) ~= "string" and type(value) ~= "table" then
    return nil, status.BadIndexRangeNoData
  end
  if range.lower >= #value then
    return nil, status.BadIndexRangeNoData
  end

  local upper = math.min(range.upper, #value - 1)
  if type(value) == "string" then
    return value:sub(range.lower + 1, upper + 1), status.Good
  end

  local result = {}
  for index = range.lower + 1, upper + 1 do
    result[#result + 1] = tools.copy(value[index])
  end
  return result, status.Good
end

local function arrayDimensions(value)
  return value.ArrayDimensions or {#value.Value}
end

local function rangeDimensions(ranges)
  local dimensions = {}
  local size = 1
  for index, range in ipairs(ranges) do
    dimensions[index] = range.upper - range.lower + 1
    size = size * dimensions[index]
  end
  return dimensions, size
end

local function dimensionsEqual(left, right)
  if #left ~= #right then
    return false
  end
  for index, dimension in ipairs(left) do
    if dimension ~= right[index] then
      return false
    end
  end
  return true
end

local function rangesFit(ranges, dimensions)
  if #ranges ~= #dimensions then
    return false
  end
  for index, dimension in ipairs(dimensions) do
    if ranges[index].upper >= dimension then
      return false
    end
  end
  return true
end

local function sourceIndex(resultIndex, dimensions, lowers, resultDimensions)
  local resultOffset = resultIndex
  local index = 0
  local stride = 1
  for dimensionIndex = #dimensions, 1, -1 do
    local resultDimension = resultDimensions[dimensionIndex]
    local coordinate = resultOffset % resultDimension
    resultOffset = resultOffset // resultDimension
    index = index + (lowers[dimensionIndex] + coordinate) * stride
    stride = stride * dimensions[dimensionIndex]
  end
  return index + 1
end

local function selectArray(value, ranges, count)
  local dimensions = arrayDimensions(value)
  if count ~= #dimensions then
    return nil, status.BadIndexRangeNoData
  end

  local lowers = {}
  local resultDimensions = {}
  local resultSize = 1
  for index, dimension in ipairs(dimensions) do
    local range = ranges[index]
    if range.lower >= dimension then
      return nil, status.BadIndexRangeNoData
    end
    local upper = math.min(range.upper, dimension - 1)
    lowers[index] = range.lower
    resultDimensions[index] = upper - range.lower + 1
    resultSize = resultSize * resultDimensions[index]
  end

  local values = {}
  for resultIndex = 0, resultSize - 1 do
    local index = sourceIndex(resultIndex, dimensions, lowers, resultDimensions)
    values[#values + 1] = tools.copy(value.Value[index])
  end

  local result = tools.copy(value)
  result.Value = values
  if value.ArrayDimensions then
    result.ArrayDimensions = resultDimensions
  end
  return result, status.Good
end

local function emptyValue(valueType, sample)
  if valueType == Type.ByteString and type(sample) == "table" then
    return {}
  end
  return ""
end

local function selectStringArray(value, ranges, dimensionCount)
  local result, code = selectArray(value, ranges, dimensionCount)
  if not result then
    return nil, code
  end

  local substringRange = ranges[dimensionCount + 1]
  local available = false
  for index, item in ipairs(result.Value) do
    local substring = slice(item, substringRange)
    if substring == nil then
      result.Value[index] = emptyValue(value.Type, item)
    else
      result.Value[index] = substring
      available = true
    end
  end
  if not available then
    return nil, status.BadIndexRangeNoData
  end
  return result, status.Good
end

function M.apply(ranges, value)
  if ranges == nil then
    return tools.copy(value), status.Good
  end

  local stringValue = value.Type == Type.String or value.Type == Type.ByteString
  if not value.IsArray then
    if not stringValue or #ranges ~= 1 then
      return nil, status.BadIndexRangeNoData
    end
    local selected, code = slice(value.Value, ranges[1])
    if not selected then
      return nil, code
    end
    local result = tools.copy(value)
    result.Value = selected
    return result, status.Good
  end

  local dimensionCount = #arrayDimensions(value)
  if stringValue and #ranges == dimensionCount + 1 then
    return selectStringArray(value, ranges, dimensionCount)
  end
  return selectArray(value, ranges, #ranges)
end

local function replacementDimensions(value, expectedDimensions, expectedSize)
  if not value.IsArray or type(value.Value) ~= "table" or #value.Value ~= expectedSize then
    return false
  end
  local dimensions = value.ArrayDimensions or {#value.Value}
  return dimensionsEqual(dimensions, expectedDimensions)
end

local function replaceSlice(current, replacement, range)
  if type(current) ~= type(replacement) or type(current) ~= "string" and type(current) ~= "table" then
    return nil, status.BadIndexRangeDataMismatch
  end
  if range.upper >= #current then
    return nil, status.BadIndexRangeNoData
  end
  if #replacement ~= range.upper - range.lower + 1 then
    return nil, status.BadIndexRangeDataMismatch
  end
  if type(current) == "string" then
    return current:sub(1, range.lower)..replacement..current:sub(range.upper + 2), status.Good
  end

  local result = tools.copy(current)
  for index = 1, #replacement do
    result[range.lower + index] = tools.copy(replacement[index])
  end
  return result, status.Good
end

local function updateArray(ranges, current, replacement)
  local dimensions = arrayDimensions(current)
  if not rangesFit(ranges, dimensions) then
    return nil, status.BadIndexRangeNoData
  end
  local expectedDimensions, expectedSize = rangeDimensions(ranges)
  if not replacementDimensions(replacement, expectedDimensions, expectedSize) then
    return nil, status.BadIndexRangeDataMismatch
  end

  local lowers = {}
  for index, range in ipairs(ranges) do
    lowers[index] = range.lower
  end
  local result = tools.copy(current)
  for resultIndex = 0, expectedSize - 1 do
    local index = sourceIndex(resultIndex, dimensions, lowers, expectedDimensions)
    result.Value[index] = tools.copy(replacement.Value[resultIndex + 1])
  end
  return result, status.Good
end

local function updateStringArray(ranges, current, replacement, dimensionCount)
  local outerRanges = {}
  for index = 1, dimensionCount do
    outerRanges[index] = ranges[index]
  end
  local dimensions = arrayDimensions(current)
  if not rangesFit(outerRanges, dimensions) then
    return nil, status.BadIndexRangeNoData
  end
  local expectedDimensions, expectedSize = rangeDimensions(outerRanges)
  if not replacementDimensions(replacement, expectedDimensions, expectedSize) then
    return nil, status.BadIndexRangeDataMismatch
  end

  local lowers = {}
  for index, range in ipairs(outerRanges) do
    lowers[index] = range.lower
  end
  local result = tools.copy(current)
  local substringRange = ranges[dimensionCount + 1]
  for resultIndex = 0, expectedSize - 1 do
    local index = sourceIndex(resultIndex, dimensions, lowers, expectedDimensions)
    local updated, code = replaceSlice(result.Value[index], replacement.Value[resultIndex + 1], substringRange)
    if not updated then
      return nil, code
    end
    result.Value[index] = updated
  end
  return result, status.Good
end

local function copyMetadata(result, replacement)
  local fields = {"StatusCode", "SourceTimestamp", "SourcePicoseconds", "ServerTimestamp", "ServerPicoseconds"}
  for _, field in ipairs(fields) do
    if replacement[field] ~= nil then
      result[field] = replacement[field]
    end
  end
end

function M.update(ranges, current, replacement)
  if current.Type ~= replacement.Type then
    return nil, status.BadTypeMismatch
  end

  local stringValue = current.Type == Type.String or current.Type == Type.ByteString
  local result
  local code
  if not current.IsArray then
    if not stringValue or replacement.IsArray or #ranges ~= 1 then
      return nil, status.BadIndexRangeNoData
    end
    local updated
    updated, code = replaceSlice(current.Value, replacement.Value, ranges[1])
    if updated then
      result = tools.copy(current)
      result.Value = updated
    end
  else
    local dimensionCount = #arrayDimensions(current)
    if stringValue and #ranges == dimensionCount + 1 then
      result, code = updateStringArray(ranges, current, replacement, dimensionCount)
    elseif #ranges == dimensionCount then
      result, code = updateArray(ranges, current, replacement)
    else
      return nil, status.BadIndexRangeNoData
    end
  end
  if not result then
    return nil, code
  end
  copyMetadata(result, replacement)
  return result, status.Good
end

return M
