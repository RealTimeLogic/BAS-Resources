-- Load only the protocol selected by the caller.
return {
   connect=function(...) return require"mqtt3c".connect(...) end,
   create=function(...) return require"mqtt5c".create(...) end
}
