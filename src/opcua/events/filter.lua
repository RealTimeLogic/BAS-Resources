local const = require("opcua.const")
local attributeOperand = require("opcua.events.attribute_operand")
local filterCompiler = require("opcua.events.filter_compiler")
local filterOperators = require("opcua.events.filter_operators")
local status = require("opcua.status_codes")
local tools = require("opcua.tools")

local Op = const.FilterOperator

local M = {}

local function filterResult(selectResults, elementResults)
  return {
    TypeId = "i=734",
    Body = {
      SelectClauseResults = selectResults,
      SelectClauseDiagnosticInfos = {},
      WhereClauseResult = {
        ElementResults = elementResults,
        ElementDiagnosticInfos = {},
      },
    },
  }
end

local function validateOperand(services, operand, elementIndex, elementCount)
  if type(operand) ~= "table" or type(operand.Body) ~= "table" then
    return status.BadFilterOperandInvalid
  end
  local kind = filterCompiler.operandType(operand.TypeId)
  if not kind then
    return status.BadFilterOperandInvalid
  end
  if kind == "element" then
    local index = operand.Body.Index
    if not tools.uint32Valid(index) or index + 1 <= elementIndex or index >= elementCount then
      return status.BadFilterElementInvalid
    end
  elseif kind == "literal" then
    local value = operand.Body.Value
    if type(value) ~= "table" or value.Type ~= const.VariantType.Null and not tools.variantValid(value) then
      return status.BadFilterLiteralInvalid
    end
  elseif kind == "simple" then
    local resolved, code = attributeOperand.resolveSimple(services.nodeset, operand.Body)
    return code, resolved
  elseif kind == "attribute" then
    local resolved, code = attributeOperand.resolve(services.nodeset, operand.Body)
    return code, resolved
  end
  return status.Good
end

local function validateElement(services, element, elementIndex, elementCount, errOn)
  local op = element.FilterOperator
  if not filterOperators.names[op] then
    if op < Op.Equals or op > Op.BitwiseOr then
      return status.BadFilterOperatorInvalid
    end
    return status.BadFilterOperatorUnsupported
  end
  local operands = element.FilterOperands
  local count = filterOperators.operandCounts[op]
  if (count and #operands ~= count) or (op == Op.InList and #operands < 2) then
    return status.BadFilterOperandCountMismatch
  end
  local resolvedOperands = {}
  local operandResults = {}
  local operandError
  for i, operand in ipairs(operands) do
    local code, resolved = validateOperand(services, operand, elementIndex, elementCount)
    operandResults[i] = code
    if code ~= status.Good then
      operandError = operandError or code
    else
      resolvedOperands[i] = resolved
    end
  end
  local wildcardOperand = operands[2]
  if op == Op.Like and operandResults[2] == status.Good and filterCompiler.operandType(wildcardOperand.TypeId) == "literal" and not filterOperators.likePatternValid(wildcardOperand.Body.Value, errOn) then
    operandResults[2] = status.BadFilterOperandInvalid
    operandError = operandError or status.BadFilterOperandInvalid
  end
  if operandError then
    return operandError, nil, operandResults
  end
  return status.Good, resolvedOperands
end

function M.compile(services, extensionObject)
  if not tools.extensionObjectValid(extensionObject, "i=725") then
    return nil, {TypeId = "i=0"}, status.BadMonitoredItemFilterInvalid
  end

  local body = extensionObject.Body
  local errOn = services.trace and services.trace.errOn
  local select = body.SelectClauses
  if #select == 0 then
    return nil, filterResult({}, {}), status.BadEventFilterInvalid
  end

  local selectResults = {}
  local selectOperands = {}
  local invalidSelect
  for i, clause in ipairs(select) do
    local resolved, code = attributeOperand.resolveSimple(services.nodeset, clause)
    selectResults[i] = code
    if code ~= status.Good then
      invalidSelect = true
    else
      selectOperands[i] = resolved
    end
  end

  local elements = body.WhereClause.Elements
  local compiledElements = tools.copy(elements)
  local elementResults = {}
  local simpleOperands = {}
  local invalidWhere
  for i, element in ipairs(compiledElements) do
    local code, resolved, operandResults = validateElement(services, element, i, #compiledElements, errOn)
    simpleOperands[i] = resolved
    elementResults[i] = {
      StatusCode = code,
      OperandStatusCodes = operandResults or {},
      OperandDiagnosticInfos = {},
    }
    if code ~= status.Good then
      invalidWhere = true
    end
  end

  if invalidSelect or invalidWhere then
    return nil, filterResult(selectResults, elementResults),
      status.BadEventFilterInvalid
  end

  local function resolveType(typeId)
    local node = services.nodeset[typeId]
    if not node or node.Attrs.NodeClass ~= const.NodeClass.DataType then
      return
    end
    local info = services.nodeset:getTypeInfo(typeId)
    return info and info:getBaseId() or nil
  end
  local matcher = filterCompiler.compile(compiledElements, resolveType, simpleOperands, errOn)
  if not matcher then
    return nil, filterResult(selectResults, elementResults),
      status.BadEventFilterInvalid
  end
  return {selectOperands = selectOperands, matcher = matcher}, filterResult(selectResults, elementResults), status.Good
end

function M.matches(compiled, event, isSubtype)
  return filterOperators.truth(
    compiled.matcher(event, isSubtype)) == true
end

function M.project(compiled, event)
  local fields = {}
  for i, operand in ipairs(compiled.selectOperands) do
    fields[i] = attributeOperand.evaluate(operand, event)
  end
  return fields
end

return M
