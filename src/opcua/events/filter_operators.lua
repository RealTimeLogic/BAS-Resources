local compat = require("opcua.compat")
local const = require("opcua.const")
local tools = require("opcua.tools")
local traceE = require("opcua.trace").err

local Op = const.FilterOperator
local Type = const.VariantType

local M = {}

M.names = {
  [Op.Equals] = "equals",
  [Op.IsNull] = "isNull",
  [Op.GreaterThan] = "greaterThan",
  [Op.LessThan] = "lessThan",
  [Op.GreaterThanOrEqual] = "greaterThanOrEqual",
  [Op.LessThanOrEqual] = "lessThanOrEqual",
  [Op.Like] = "like",
  [Op.Not] = "logicalNot",
  [Op.Between] = "between",
  [Op.InList] = "inList",
  [Op.And] = "logicalAnd",
  [Op.Or] = "logicalOr",
  [Op.Cast] = "cast",
  [Op.OfType] = "ofType",
  [Op.BitwiseAnd] = "bitwiseAnd",
  [Op.BitwiseOr] = "bitwiseOr",
}

M.operandCounts = {
  [Op.Equals] = 2,
  [Op.IsNull] = 1,
  [Op.GreaterThan] = 2,
  [Op.LessThan] = 2,
  [Op.GreaterThanOrEqual] = 2,
  [Op.LessThanOrEqual] = 2,
  [Op.Like] = 2,
  [Op.Not] = 1,
  [Op.Between] = 3,
  [Op.And] = 2,
  [Op.Or] = 2,
  [Op.Cast] = 2,
  [Op.OfType] = 1,
  [Op.BitwiseAnd] = 2,
  [Op.BitwiseOr] = 2,
}

local precedence = {
  [Type.Double] = 1,
  [Type.Float] = 2,
  [Type.Int64] = 3,
  [Type.UInt64] = 4,
  [Type.Int32] = 5,
  [Type.UInt32] = 6,
  [Type.StatusCode] = 7,
  [Type.Int16] = 8,
  [Type.UInt16] = 9,
  [Type.SByte] = 10,
  [Type.Byte] = 11,
  [Type.Boolean] = 12,
  [Type.Guid] = 13,
  [Type.String] = 14,
  [Type.ExpandedNodeId] = 15,
  [Type.NodeId] = 16,
  [Type.LocalizedText] = 17,
  [Type.QualifiedName] = 18,
}

local integer = {
  [Type.SByte] = {8, true, tools.sbyteValid},
  [Type.Byte] = {8, false, tools.byteValid},
  [Type.Int16] = {16, true, tools.int16Valid},
  [Type.UInt16] = {16, false, tools.uint16Valid},
  [Type.Int32] = {32, true, tools.int32Valid},
  [Type.UInt32] = {32, false, tools.uint32Valid},
  [Type.Int64] = {64, true, tools.int64Valid},
  [Type.UInt64] = {64, false, tools.uint64Valid},
}

local numeric = {
  [Type.Boolean] = true,
  [Type.SByte] = true,
  [Type.Byte] = true,
  [Type.Int16] = true,
  [Type.UInt16] = true,
  [Type.Int32] = true,
  [Type.UInt32] = true,
  [Type.Int64] = true,
  [Type.UInt64] = true,
  [Type.Float] = true,
  [Type.Double] = true,
}

local ordered = {
  [Type.SByte] = true,
  [Type.Byte] = true,
  [Type.Int16] = true,
  [Type.UInt16] = true,
  [Type.Int32] = true,
  [Type.UInt32] = true,
  [Type.Int64] = true,
  [Type.UInt64] = true,
  [Type.Float] = true,
  [Type.Double] = true,
  [Type.DateTime] = true,
}

-- Normalize a public operand, including an intermediate Boolean, to a Variant.
local function variant(value)
  if value == nil then return end
  if type(value) == "table" and value.Type ~= nil then return value end
  if type(value) == "boolean" then
    return {Type = Type.Boolean, Value = value}
  end
end

-- Report whether an already normalized Variant represents OPC UA NULL.
local function null(value)
  return value == nil or value.Type == Type.Null or value.Value == nil
end

-- Check whether OPC UA Part 4, Section 7.7.3 permits an implicit conversion.
local function implicitAllowed(source, target)
  if source == target then return true end
  if numeric[source] and numeric[target] then
    if source == Type.Boolean then return target ~= Type.Boolean end
    return target ~= Type.Boolean and precedence[target] < precedence[source]
  end
  if source == Type.String and
      (numeric[target] or target == Type.Guid) then
    return true
  end
  return (source == Type.NodeId and
      (target == Type.ExpandedNodeId or target == Type.String)) or
    (source == Type.ExpandedNodeId and target == Type.String) or
    (source == Type.LocalizedText and target == Type.String) or
    (source == Type.QualifiedName and
      (target == Type.String or target == Type.LocalizedText)) or
    (source == Type.UInt16 and target == Type.StatusCode)
end

-- Check whether Cast permits an explicit source-to-target conversion.
local function explicitAllowed(source, target)
  if implicitAllowed(source, target) then return true end
  if numeric[source] and numeric[target] then return true end
  if source == Type.StatusCode and integer[target] then return true end
  if integer[source] and target == Type.StatusCode then return true end
  if target == Type.String then
    return numeric[source] or source == Type.ByteString or
      source == Type.DateTime or source == Type.Guid
  end
  if source == Type.String then
    return target == Type.DateTime or target == Type.NodeId or
      target == Type.ExpandedNodeId or target == Type.LocalizedText or
      target == Type.QualifiedName
  end
  return (source == Type.ExpandedNodeId and target == Type.NodeId) or
    (source == Type.Guid and target == Type.ByteString) or
    (source == Type.ByteString and target == Type.Guid)
end

-- Convert a Boolean, String, or numeric scalar to its Lua numeric value.
local function numberValue(source, value)
  if source == Type.Boolean then
    return (value == true or value == 1) and 1 or 0
  elseif source == Type.String then
    return tonumber(value)
  end
  return type(value) == "number" and value or nil
end

-- Convert and range-check a scalar for an integer target DataType.
local function integerValue(source, target, value)
  local number = numberValue(source, value)
  if number == nil then return end
  if source == Type.Float or source == Type.Double or source == Type.String then
    number = math.modf(number + 0.5)
  end
  number = math.tointeger(number)
  local info = integer[target]
  return number and info[3](number) and number or nil
end

-- Format a 16-byte ByteString as an OPC UA Guid value.
local function byteStringToGuid(value)
  value = type(value) == "table" and tools.makeString(value) or value
  if type(value) ~= "string" or #value ~= 16 then return end
  local hex = value:gsub(".", function(char)
    return string.format("%02x", string.byte(char))
  end)
  return hex:sub(1, 8).."-"..hex:sub(9, 12).."-"..hex:sub(13, 16)..
    "-"..hex:sub(17, 20).."-"..hex:sub(21)
end

-- Convert a valid OPC UA Guid into its 16-byte ByteString representation.
local function guidToByteString(value)
  if not tools.guidValid(value) then return end
  local hex = value:gsub("-", "")
  return hex:gsub("..", function(pair)
    return string.char(tonumber(pair, 16))
  end)
end

-- Copy StatusCode bits into an integer of the requested width and signedness.
local function statusToInteger(target, value)
  if not tools.uint32Valid(value) then return end
  if target == Type.UInt16 or target == Type.Int16 then
    value = (math.tointeger(value) >> 16) & 0xFFFF
    if target == Type.Int16 and value >= 0x8000 then
      value = value - 0x10000
    end
    return value
  elseif target == Type.Int32 and value >= 0x80000000 then
    return value - 0x100000000
  end
  return value
end

-- Copy integer bits into a StatusCode, shifting 16-bit sources as specified.
local function integerToStatus(source, value)
  if not integer[source] or type(value) ~= "number" then return end
  value = math.tointeger(value)
  if not value then return end
  if integer[source][1] == 16 then
    return (value & 0xFFFF) << 16
  end
  return value & 0xFFFFFFFF
end

-- Apply the OPC UA explicit and implicit scalar conversions to String.
local function toString(source, value)
  if source == Type.Boolean then
    return (value == true or value == 1) and "1" or "0"
  elseif numeric[source] then
    return tostring(value)
  elseif source == Type.ByteString then
    return tools.byteStringToString(value)
  elseif source == Type.DateTime then
    return type(value) == "number" and compat.to_datestring(value) or nil
  elseif source == Type.Guid or source == Type.NodeId or
      source == Type.ExpandedNodeId then
    return type(value) == "string" and value or nil
  elseif source == Type.LocalizedText then
    return type(value) == "table" and value.Text or nil
  elseif source == Type.QualifiedName then
    return type(value) == "table" and value.Name or nil
  end
end

-- Convert one scalar between built-in DataTypes, returning nil on failure.
local function convertScalar(source, target, value)
  if source == target then return value end
  if integer[target] then
    if source == Type.StatusCode then
      return statusToInteger(target, value)
    end
    return integerValue(source, target, value)
  elseif target == Type.Float or target == Type.Double then
    return numberValue(source, value)
  elseif target == Type.Boolean then
    if source == Type.String then
      local lower = value:lower()
      if lower == "true" or lower == "1" then return true end
      if lower == "false" or lower == "0" then return false end
      return
    end
    local number = numberValue(source, value)
    if number == nil then return end
    return number ~= 0
  elseif target == Type.StatusCode then
    return integerToStatus(source, value)
  elseif target == Type.String then
    return toString(source, value)
  elseif target == Type.DateTime and source == Type.String then
    local success, result = pcall(compat.to_timestamp, value)
    return success and result or nil
  elseif target == Type.Guid then
    if source == Type.String then
      return tools.guidValid(value) and value or nil
    end
    return byteStringToGuid(value)
  elseif target == Type.ByteString then
    return guidToByteString(value)
  elseif target == Type.NodeId or target == Type.ExpandedNodeId then
    return tools.nodeIdValid(value) and value or nil
  elseif target == Type.LocalizedText then
    if source == Type.QualifiedName then value = value.Name end
    return type(value) == "string" and {Locale = "", Text = value} or nil
  elseif target == Type.QualifiedName then
    return type(value) == "string" and {ns = 0, Name = value} or nil
  end
end

-- Convert a scalar or array Variant using implicit or explicit conversion rules.
local function convert(value, target, implicit)
  if null(value) then return end
  local source = value.Type
  if source == target then return value end
  if not (implicit and implicitAllowed(source, target) or
      not implicit and explicitAllowed(source, target)) then
    return
  end

  if value.IsArray then
    if type(value.Value) ~= "table" then return end
    local result = {}
    for i, item in ipairs(value.Value) do
      result[i] = convertScalar(source, target, item)
      if result[i] == nil then return end
    end
    return {
      Type = target,
      Value = result,
      IsArray = true,
      ArrayDimensions = value.ArrayDimensions,
    }
  end

  local result = convertScalar(source, target, value.Value)
  return result ~= nil and {Type = target, Value = result} or nil
end

-- Implicitly reduce a one-element array Variant to a scalar Variant.
local function scalarize(value)
  if not value.IsArray then return value end
  if type(value.Value) ~= "table" or #value.Value ~= 1 then return end
  return {Type = value.Type, Value = value.Value[1]}
end

-- Convert operands to their highest-precedence common type for comparison.
local function common(...)
  local count = select("#", ...)
  local values, target, sameType = {}, nil, true
  for i = 1, count do
    local value = select(i, ...)
    if null(value) then return end
    values[i] = value
    if not target then
      target = value.Type
    elseif value.Type ~= target then
      sameType = false
    end
  end
  if not sameType then
    target = nil
    for i = 1, count do
      local valueType = values[i].Type
      if not precedence[valueType] then return end
      if not target or precedence[valueType] < precedence[target] then
        target = valueType
      end
    end
  end
  for i = 1, count do
    values[i] = convert(values[i], target, true)
    if not values[i] then return end
  end

  local hasArray, hasScalar
  for i = 1, count do
    hasArray = hasArray or values[i].IsArray
    hasScalar = hasScalar or not values[i].IsArray
  end
  if hasArray and hasScalar then
    for i = 1, count do
      values[i] = scalarize(values[i])
      if not values[i] then return end
    end
  end
  return values
end

-- Detect null or empty arrays, Strings, and ByteStrings for equality rules.
local function empty(value)
  if value.IsArray then
    return value.Value == nil or
      type(value.Value) == "table" and #value.Value == 0
  elseif value.Type == Type.String or value.Type == Type.ByteString then
    return value.Value == nil or value.Value == "" or
      type(value.Value) == "table" and #value.Value == 0
  end
  return false
end

-- Compare two normalized Variants using conversion and null/empty equivalence.
local function equalVariants(a, b)
  if a and b and a.Type == b.Type and empty(a) and empty(b) then return true end
  if null(a) or null(b) then return nil end
  local values = common(a, b)
  if not values then return false end
  return tools.deepEqual(values[1].Value, values[2].Value)
end

-- Evaluate OPC UA Equals with type conversion and null/empty equivalence.
function M.equals(a, b)
  return equalVariants(variant(a), variant(b))
end

-- Evaluate an ordered comparison after converting operands to a common type.
local function compare(a, b, operation)
  local values = common(a, b)
  if not values then
    if null(a) or null(b) then return nil end
    return false
  end
  a, b = values[1], values[2]
  if a.IsArray or b.IsArray or not ordered[a.Type] then return false end
  return operation(a.Value, b.Value)
end

-- Apply the Lua greater-than operation to converted scalar values.
local function greater(left, right) return left > right end
-- Apply the Lua less-than operation to converted scalar values.
local function less(left, right) return left < right end
-- Apply the Lua greater-than-or-equal operation to converted scalar values.
local function greaterEqual(left, right) return left >= right end
-- Apply the Lua less-than-or-equal operation to converted scalar values.
local function lessEqual(left, right) return left <= right end

-- Evaluate the GreaterThan FilterOperator.
function M.greaterThan(a, b)
  return compare(variant(a), variant(b), greater)
end

-- Evaluate the LessThan FilterOperator.
function M.lessThan(a, b)
  return compare(variant(a), variant(b), less)
end

-- Evaluate the GreaterThanOrEqual FilterOperator.
function M.greaterThanOrEqual(a, b)
  return compare(variant(a), variant(b), greaterEqual)
end

-- Evaluate the LessThanOrEqual FilterOperator.
function M.lessThanOrEqual(a, b)
  return compare(variant(a), variant(b), lessEqual)
end

-- Evaluate IsNull for a missing or explicitly null Variant.
function M.isNull(value)
  return null(variant(value))
end

-- Resolve an operand to Boolean or return nil for the logical NULL state.
function M.truth(value)
  value = variant(value)
  if null(value) then return nil end
  value = convert(value, Type.Boolean, true)
  if not value then return nil end
  return value.Value == true or value.Value == 1
end

-- Evaluate logical Not while preserving the NULL state.
function M.logicalNot(value)
  value = M.truth(value)
  if value == nil then return nil end
  return not value
end

-- Evaluate logical And using the OPC UA three-valued truth table.
function M.logicalAnd(a, b)
  a, b = M.truth(a), M.truth(b)
  if a == false or b == false then return false end
  if a == nil or b == nil then return nil end
  return true
end

-- Evaluate logical Or using the OPC UA three-valued truth table.
function M.logicalOr(a, b)
  a, b = M.truth(a), M.truth(b)
  if a == true or b == true then return true end
  if a == nil or b == nil then return nil end
  return false
end

-- Test whether an ordered value lies within the inclusive converted bounds.
function M.between(value, low, high)
  value, low, high = variant(value), variant(low), variant(high)
  if null(value) or null(low) or null(high) then return nil end
  local values = common(value, low, high)
  if not values or values[1].IsArray or not ordered[values[1].Type] then
    return false
  end
  return values[1].Value >= values[2].Value and
    values[1].Value <= values[3].Value
end

-- Compare a value with each list member and propagate NULL when appropriate.
function M.inList(value, ...)
  value = variant(value)
  if null(value) then return nil end
  local sawNull = false
  for i = 1, select("#", ...) do
    local result = equalVariants(value, variant(select(i, ...)))
    if result then return true end
    sawNull = sawNull or result == nil
  end
  if sawNull then return nil end
  return false
end

-- Escape one character so Lua pattern matching treats it literally.
local function escape(char)
  return char:gsub("([%%%[%]%(%)%.%+%-%*%?%^%$])", "%%%1")
end

-- Translate an OPC UA Like expression into an anchored Lua pattern.
local function pattern(value)
  local result, index = {"^"}, 1
  while index <= #value do
    local char = value:sub(index, index)
    if char == "%" then
      result[#result + 1] = ".*"
    elseif char == "_" then
      result[#result + 1] = "."
    elseif char == "\\" then
      index = index + 1
      if index > #value then return end
      result[#result + 1] = escape(value:sub(index, index))
    elseif char == "[" then
      local close = value:find("]", index + 1, true)
      if not close or close == index + 1 then return end
      local list = value:sub(index + 1, close - 1)
      if list == "^" then return end
      list = list:gsub("%%", "%%%%")
      result[#result + 1] = "["..list.."]"
      index = close
    else
      result[#result + 1] = escape(char)
    end
    index = index + 1
  end
  result[#result + 1] = "$"
  return table.concat(result)
end

local function match(value, luaPattern, errOn)
  local success, result = pcall(string.match, value, luaPattern)
  if not success then
    if errOn then traceE("events.filter | Invalid Lua pattern generated for Like: "..tostring(result)) end
    return false
  end
  return true, result
end

-- Check a literal Like operand while the ContentFilter is compiled.
function M.likePatternValid(wildcard, errOn)
  wildcard = variant(wildcard)
  if null(wildcard) then
    return true
  end
  wildcard = convert(wildcard, Type.String, true)
  if not wildcard or wildcard.IsArray then
    return true
  end
  local luaPattern = pattern(wildcard.Value)
  if not luaPattern then
    return false
  end
  local success = match(wildcard.Value, luaPattern, errOn)
  return success
end

-- Evaluate a case-sensitive OPC UA Like pattern against a String operand.
function M.like(value, wildcard, errOn)
  value, wildcard = variant(value), variant(wildcard)
  if null(value) or null(wildcard) then return nil end
  value, wildcard = convert(value, Type.String, true),
    convert(wildcard, Type.String, true)
  if not value or not wildcard or value.IsArray or wildcard.IsArray then
    return false
  end
  local luaPattern = pattern(wildcard.Value)
  if not luaPattern then return false end
  local success, result = match(value.Value, luaPattern, errOn)
  return success and result ~= nil
end

-- Resolve Cast's DataType NodeId to a supported built-in Variant type.
local function targetType(target, resolveType)
  if null(target) or
      (target.Type ~= Type.NodeId and target.Type ~= Type.ExpandedNodeId) then
    return
  end
  local id = target.Value
  local builtin = type(id) == "string" and id:match("^i=(%d+)$")
  builtin = builtin and tonumber(builtin) or nil
  if precedence[builtin] or builtin == Type.ByteString or
      builtin == Type.DateTime or builtin == Type.XmlElement then
    return builtin
  end
  local base = resolveType and resolveType(id)
  base = type(base) == "string" and base:match("^i=(%d+)$") or nil
  base = base and tonumber(base) or nil
  if precedence[base] or base == Type.ByteString or
      base == Type.DateTime or base == Type.XmlElement then
    return base
  end
end

-- Evaluate Cast, returning a converted Variant or NULL when conversion fails.
function M.cast(value, target, resolveType)
  value, target = variant(value), variant(target)
  local targetId = targetType(target, resolveType)
  return targetId and convert(value, targetId, false) or nil
end

-- Normalize an integer to the selected result width and signedness.
local function normalizeInteger(value, info)
  if info[1] == 64 then return value end
  local modulus = 1 << info[1]
  value = value & (modulus - 1)
  if info[2] and value >= modulus >> 1 then return value - modulus end
  return value
end

-- Extract and normalize integer operands and determine their bitwise result type.
function M.bitwiseOperands(a, b)
  a, b = variant(a), variant(b)
  local left = a and integer[a.Type]
  local right = b and integer[b.Type]
  if not left or not right then return end
  local resultType
  if left[1] ~= right[1] then
    resultType = left[1] > right[1] and a.Type or b.Type
  else
    resultType = left[2] and a.Type or right[2] and b.Type or a.Type
  end
  local info = integer[resultType]
  return normalizeInteger(a.Value, info),
    normalizeInteger(b.Value, info), resultType
end

-- Test whether an EventType equals or derives from the requested ObjectType.
function M.ofType(eventType, typeDefinition, isSubtype)
  if type(typeDefinition) ~= "table" or
      (typeDefinition.Type ~= Type.NodeId and
       typeDefinition.Type ~= Type.ExpandedNodeId) then
    return false
  end
  if null(typeDefinition) then return nil end
  return not not isSubtype(eventType, typeDefinition.Value)
end

return M
