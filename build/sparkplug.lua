-- Run from the repository root with a protobuf-enabled xlua after a schema change.
local pb=require"pb"
pb.option("encode_order")
local base="src/sparkplug/sparkplug_b"
local source <close> = assert(io.open(base..".proto","rb"))
local data=assert(dofile("../lua-protobuf/protoc.lua"):compile(source:read"a"))
local file=assert(io.open(base..".pb","wb"))
assert(file:write(data))
assert(file:close())
