-- Minify Lua modules and host startup scripts in a disposable copy of the resource tree.
-- Lua's compiler validates the layout change and each group of local renames.
local lpeg = require "lpeg"
local P, R, S, C, Cmt, Cp = lpeg.P, lpeg.R, lpeg.S, lpeg.C, lpeg.Cmt, lpeg.Cp
local alpha = R("az", "AZ") + P"_"
local digit = R"09"
local hex = digit + R("af", "AF")
local name = alpha * (alpha + digit)^0
local number = P"0" * S"xX" * (hex^1 * (P"." * hex^0)^-1 + P"." * hex^1)
                 * (S"pP" * S"+-"^-1 * digit^1)^-1
             + (digit^1 * (P"." * digit^0)^-1 + P"." * digit^1)
                 * (S"Ee" * S"+-"^-1 * digit^1)^-1
local long = Cmt(P"[" * C(P"="^0) * P"[", function(s, pos, eq)
   local _, last = s:find("]"..eq.."]", pos, true)
   return last and last + 1
end)
local function quoted(q)
   return P(q) * (P"\\" * P(1) + (1 - S(q.."\\")))^0 * P(q)
end
local comment = P"--" * (long + (1 - S"\r\n")^0)
local newline = P"\r\n" + P"\n\r" + S"\r\n"
local keepLines = lpeg.Cs((newline / "\n" + (1 - S"\r\n")^1 / "")^0)
local horizontal = S" \t\f\v"
local blankLine = horizontal^0 * newline + horizontal^1 * -P(1)
local compactGap = lpeg.Cs((comment + newline * (blankLine^0 / "") + 1)^0)
local leadingGap = blankLine^0 * compactGap
local op = P"..." + P".." + P"//" + P"<<" + P">>" + P"<=" + P">=" + P"==" + P"~=" + P"::"
local function tagged(tag, patt) return lpeg.Cc(tag) * patt * Cp() end
local token = tagged("gap", S" \t\r\n\f\v"^1) + tagged("comment", comment)
   + tagged("word", name) + tagged("number", number) + tagged("literal", quoted("'") + quoted('"') + long)
   + tagged("op", op + P(1))
local reserved = {}
for k in ("and break do else elseif end false for function global goto if in local nil not or repeat return then true until while _ENV"):gmatch("%S+") do
   reserved[k] = true
end

local function needsSpace(a, b)
   if a.kind == "word" or a.kind == "number" then
      if b.kind == "word" or b.kind == "number" then return true end
      if a.kind == "number" and b.text:sub(1,1) == "." then return true end
   end
   if a.kind ~= "op" then return false end
   local ch = b.text:sub(1,1)
   if a.text == "." and (b.kind == "number" or ch == ".") then return true end
   if a.text == ".." and ch == "." then return true end
   if a.text == "[" and (ch == "=" or ch == "[") then return true end
   local pair = a.text:sub(-1)..ch
   return pair == "--" or pair == "//" or pair == "::" or pair == "<<" or pair == ">>"
       or pair == "<=" or pair == ">=" or pair == "~=" or pair == "=="
end

local function lex(s)
   local tokens, pending = {}, {}
   local function gap(nextToken)
      local text = table.concat(pending)
      for i = #pending,1,-1 do pending[i] = nil end
      local lower = text:lower()
      if lower:find("copyright",1,true) or lower:find("license",1,true)
         or lower:find("spdx",1,true) or lower:find("permission is hereby",1,true)
         or lower:find("(c)",1,true) then return text end
      local lines = keepLines:match(text)
      if #lines > 0 then return lines end
      if #text > 0 and tokens[#tokens] and nextToken and needsSpace(tokens[#tokens],nextToken) then return " " end
      return ""
   end
   local pos = 1
   while pos <= #s do
      local kind, after = token:match(s,pos)
      local text = s:sub(pos,after-1)
      if kind == "gap" or kind == "comment" then
         pending[#pending+1] = text
      else
         local t = {kind=kind, text=text}
         t.gap = gap(t)
         tokens[#tokens+1] = t
      end
      pos = after
   end
   return tokens,gap()
end

local function spellings(tokens)
   local candidate, used, occurrences, functions = {}, {}, {}, {}
   local scope = {first=1, last=#tokens}
   local function at(i) return tokens[i] and tokens[i].text end
   local function afterAttribute(i)
      if at(i) == "<" and at(i+2) == ">" then
         tokens[i+1].attribute = true
         return i+3
      end
      return i
   end
   local function mark(i,public)
      local t = tokens[i]
      if t and t.kind == "word" and not reserved[t.text] then
         t.binding = public and "global" or "local"
         if not public and #t.text > 1 then candidate[t.text] = true end
      end
   end
   for i,t in ipairs(tokens) do
      local key = t.text
      if key == "end" or key == "elseif" or key == "else" or key == "until" then
         -- Count uses in an until condition in the enclosing scope. This
         -- protects repeat locals for the whole condition, including closures.
         scope.last = i-1
         scope = scope.parent
      end
      if key == "do" and scope.forHeader then
         scope.forHeader = nil
      elseif t.opensFunction or key == "do" or key == "then" or key == "else"
         or key == "for" or key == "repeat" then
         scope = {first=i, parent=scope, forHeader=key=="for"}
      end
      if t.kind == "word" and not reserved[key] then
         if at(i-1) ~= "." and at(i-1) ~= ":" and at(i-1) ~= "::" and at(i-1) ~= "goto"
            and not t.attribute then
            used[key] = used[key] or {}
            used[key][scope] = true
            occurrences[key] = (occurrences[key] or 0) + 1
            t.canRename = true
            if at(i+1) == "=" and at(i+2) == "function" then functions[key] = true end
         end
      end
      if key == "local" or key == "for" or key == "global" then
         local j = afterAttribute(i+1)
         local public = key == "global"
         if at(j) == "function" then mark(j+1,public)
         else
            repeat
               mark(j,public)
               local declared = at(j)
               j = afterAttribute(j+1)
               if at(j) == "=" and at(j+1) == "function" then functions[declared] = true end
               if at(j) ~= "," then break end
               j=j+1
            until not tokens[j]
         end
      elseif key == "function" then
         local j=i+1
         if tokens[j] and tokens[j].kind == "word" and at(j+1) == "(" then
            functions[at(j)] = true
         end
         while tokens[j] and (tokens[j].kind == "word" or at(j)=="." or at(j)==":") do j=j+1 end
         if at(j)=="(" then
            -- The function name belongs to its parent, the parameters to the new scope.
            tokens[j].opensFunction = true
            j=j+1
            while tokens[j] and at(j) ~= ")" do mark(j); j=j+1 end
         end
      end
   end
   local list = {}
   for key in pairs(candidate) do list[#list+1] = key end
   table.sort(list,function(a,b)
      local na,nb = occurrences[a] or 0,occurrences[b] or 0
      if na ~= nb then return na > nb end
      if functions[a] ~= functions[b] then return functions[a] == true end
      return a < b
   end)
   return list,used,functions
end

local alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
local function shortName(n)
   local out = ""
   repeat
      local i = n % #alphabet + 1
      out = alphabet:sub(i,i)..out
      n = n // #alphabet - 1
   until n < 0
   return out
end

local function minify(s, chunkname)
   local function compile(text)
      return load(text,chunkname,"t",{})
   end
   local original = assert(compile(s))
   local baseline = string.dump(original,true)
   local tokens,tail = lex(s)
   local rename = {}
   local function render()
      local parts = {}
      for _,t in ipairs(tokens) do
         parts[#parts+1] = t.gap
         parts[#parts+1] = t.probe or (t.canRename and rename[t.text]) or t.text
      end
      parts[#parts+1] = tail
      return table.concat(parts)
   end
   local compact = render()
   assert(string.dump(assert(compile(compact)),false) == string.dump(original,false),
      "layout changed code or debug information in "..chunkname)
   local candidates,used,functions = spellings(tokens)
   -- Sibling blocks can share a name. An enclosing use also reserves it in
   -- nested blocks and functions, including closures that capture a local.
   local function overlaps(scopes, occupied)
      for a in pairs(scopes) do
         for b in pairs(occupied) do
            if a.first <= b.last and b.first <= a.last then return true end
         end
      end
      return false
   end
   local tests = {}
   for _,key in ipairs(candidates) do
      local n = 0
      while true do
         local short = shortName(n)
         if #short >= #key then break end
         local occupied = used[short]
         if not reserved[short] and (not occupied or not overlaps(used[key],occupied)) then
            occupied = occupied or {}
            for scope in pairs(used[key]) do occupied[scope] = true end
            used[short] = occupied
            tests[#tests+1] = {key,short}
            break
         end
         n = n+1
      end
   end
   local function matches()
      local f = compile(render())
      return f and string.dump(f,true) == baseline
   end
   -- Resolve ambiguous spellings with the compiler. Rename the declarations
   -- and one use; mask the other uses identically in both test chunks.
   -- A field, global or implicit method parameter emits different bytecode.
   local function renameFunction(key,short)
      local uses = {}
      for _,t in ipairs(tokens) do
         if t.canRename and t.text == key then
            if t.binding == "global" then
               t.canRename = false
            elseif not t.binding then
               t.probe = "_ENV"
               uses[#uses+1] = t
            end
         end
      end
      for _,t in ipairs(uses) do
         t.probe = nil
         rename[key] = nil
         local before = compile(render())
         rename[key] = short
         local after = compile(render())
         t.canRename = before and after and string.dump(before,true) == string.dump(after,true)
         t.probe = "_ENV"
      end
      for _,t in ipairs(uses) do t.probe = nil end
      rename[key] = short
      if not matches() then rename[key] = nil end
   end
   -- Spelling candidates can overlap a global or a table key. Only accept a
   -- group when the compiler emits precisely the original executable chunk.
   local function try(first,last)
      if first > last then return end
      for i=first,last do rename[tests[i][1]]=tests[i][2] end
      if matches() then return end
      for i=first,last do rename[tests[i][1]]=nil end
      if first==last then
         local key,short = table.unpack(tests[first])
         if functions[key] then renameFunction(key,short) end
         return
      end
      local mid=(first+last)//2
      try(first,mid)
      try(mid+1,last)
   end
   try(1,#tests)
   assert(matches(),"verification failed in "..chunkname)

   -- Only gaps between tokens can lose blank lines. Even stripped Lua dumps
   -- contain function definition lines, so compare again at the new positions.
   for i,t in ipairs(tokens) do
      t.gap = (i == 1 and leadingGap or compactGap):match(t.gap)
   end
   tail = (#tokens == 0 and leadingGap or compactGap):match(tail)
   local out=render()
   rename = {}
   assert(string.dump(assert(compile(out)),true) == string.dump(assert(compile(render())),true),
      "verification failed after removing blank lines in "..chunkname)
   return out
end

local root, mode = ...
local bytecode = mode == "bytecode"
if bytecode then
   -- Lua 5.5 dumpHeader for the target checked in xedge-bytecode.h.
   local header = "\27Lua\x55\0\x19\x93\r\n\x1a\n" ..
      string.pack("<Bi4BI4Bi8Bd",4,-0x5678,4,0x12345678,8,-0x5678,8,-370.5)
   assert(string.dump(minify,true):sub(1,#header)==header,"Incompatible xlua bytecode format")
   assert(os.stat(root.."/.config"),"Missing Xedge .config")
end

local function compile(source,name)
   local dump = string.dump(assert(load(source,name,"t")),true)
   assert(string.dump(assert(load(dump,name,"b")),true)==dump,"Bytecode verification failed in "..name)
   return dump
end
local startup = {[".config"]=true, [".preload"]=true, [".openports"]=true,
                 [".embapps"]=true, [".noapp"]=true, [".version"]=true}

local function processTree(dir)
   local count = 0
   for name in assert(os.files(dir)) do
      if name ~= "." and name ~= ".." then
         local path = dir.."/"..name
         if assert(os.stat(path)).isdir then
            count = count + processTree(path)
         elseif name:sub(-4) == ".lua" or dir == root and (name == ".config" or not bytecode and startup[name]) then
            local input = assert(io.open(path, "rb"))
            local source = assert(input:read("a"))
            assert(input:close())
            local output = (bytecode and compile or minify)(source, "@"..path)
            local dest = assert(io.open(path, "wb"))
            assert(dest:write(output))
            assert(dest:close())
            count = count + 1
         end
      end
   end
   return count
end

print(("%s and verified %d Lua files."):format(bytecode and "Precompiled (stripped)" or "Minified",processTree(root)))
