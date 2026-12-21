-- Backward compat wrapper

local function create(op)
   tracep(false,8,"WARNING: using deprecated SMQ broker. Use the new SMQ Hub instead\n",
	 debug.traceback())
   op.rndtid=true
   local hub,err = require"smq.hub".create(op)
   if hub then
      -- Preserve the old argument counts even if the hub adds optional parameters.
      local api={
         gettid=0, peers=0, queuesize=0, subtopics=0, topics=0,
         etid2peer=1, onmsg=1, setkeepalive=1, sock2peer=1, subtopic2tid=1,
         tid2subtopic=1, tid2topic=1, topic2tid=1, unobserve=1, unsubscribe=1,
         connect=2, create=2, createsub=2, observe=2, shutdown=2, subscribe=2
      }
      for key,n in pairs(api) do
         if n==0 then api[key]=function() return hub[key](hub) end
         elseif n==1 then api[key]=function(a) return hub[key](hub,a) end
         else api[key]=function(a,b) return hub[key](hub,a,b) end
         end
      end
      api.publish=function(data,topic,subtopic) return hub:publish(data,topic,subtopic) end
      api.getbroker=function() return hub end
      return api
   end
   return nil,err
end

return {
   create=create,
   isSMQ=require"smq.hub".isSMQ
}
