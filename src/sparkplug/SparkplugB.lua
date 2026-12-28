-- Sparkplug B client. Copyright (c) Real Time Logic LLC, 2026.
local fmt,slower,tinsert=string.format,string.lower,table.insert
local PayloadNS <const> = ".rtl.sp.Frame"

local pb=(function()
   local ok,pb=pcall(require,"pb")
   assert(ok, "The lua protobuf C module is not included in the server")
   local vm=ba.openio"vm"
   local fp <close> = assert(vm:open".lua/rtl-sparkplug.pb","Missing .lua/rtl-sparkplug.pb")
   local data=fp:read"*a"
   assert(data and #data>0 and pb.load(data) and pb.type(PayloadNS), "Invalid Sparkplug descriptor")
   return pb
end)()

local function timestamp()
   local sec,nsec=ba.datetime"NOW":ticks()
   local ms=nsec//1000000
   if math.maxinteger < 2^32 then
      -- lua-protobuf accepts decimal uint64 input without losing precision.
      return fmt("%d%03d",sec,ms)
   end
   return sec*1000+ms
end

--------------------------- Encode ------------------------

local DataTypes <const> = {
   int8 = 1,
   int16 = 2,
   int = 3,
   int32 = 3,
   int64 = 4,
   uint8 = 5,
   uint16 = 6,
   uint32 = 7,
   uint64 = 8,
   float = 9,
   double = 10,
   boolean = 11,
   string = 12,
   datetime = 13,
   text = 14,
   uuid = 15,
   dataset = 16,
   bytes = 17,
   file = 18,
   template = 19,
   propertyset	   = 20,
   propertysetlist = 21,
}


local RDataTypes <const> = {
   "int8",
   "int16",
   "int32",
   "int64",
   "uint8",
   "uint16",
   "uint32",
   "uint64",
   "float",
   "double",
   "boolean",
   "string",
   "datetime",
   "text",
   "uuid",
   "dataset",
   "bytes",
   "file",
   "template",
   "propertyset",
   "propertysetlist"
}


local DataTypeNames <const> = {
   "int_value", --Int8
   "int_value", --Int16
   "int_value", --Int32
   "long_value", --Int64
   "int_value", --UInt8
   "int_value", --UInt16
   "int_value", --UInt32
   "long_value", --UInt64
   "float_value", --Float
   "double_value", --Double
   "boolean_value", --Boolean
   "string_value", --String
   "long_value", --DateTime
   "string_value", --Text
   "string_value", --UUID
   "dataset_value", --DataSet
   "bytes_value", --Bytes
   "bytes_value", --File
   "template_value", --Template
   "propertyset_value",
   "propertysets_value",
}

local encMetrics,encPropertySet -- forward decl. functions


local function encPropVal(pT,level)
   if "table" ~= type(pT) then error("property value not a table",level) end
   local dt=DataTypes[slower(pT.type or "")]
   if not dt then error("Unknown Property type",level) end
   if nil == pT.value then
      if not pT.is_null then error("Property missing value",level) end
   elseif DataTypes.propertyset==dt then
      encPropertySet(pT.value,level+1)
   elseif DataTypes.propertysetlist==dt then
      if "table" ~= type(pT.value) then error("PropertySetList not a table",level) end
      for _, p in ipairs(pT.value.propertyset) do encPropertySet(p,level+1) end
   end
   pT.type,pT[DataTypeNames[dt]]=dt,pT.value
   pT.value=nil
end

encPropertySet=function(prT,level)
   local values=prT.values
   if "table" ~= type(prT) then error("PropertySet not a table",level) end
   if "table" ~= type(prT.keys) then error("PropertySet.keys not a table",level) end
   if "table" ~= type(values) then error("PropertySet.values not a table",level) end
   if #prT.keys ~= #values then error("PropertySet #keys not equ #values",level) end
   for _,p in ipairs(values) do encPropVal(p,level+1) end
end

local function paramErr(msg,ix,name,level)
   error(fmt("parameter %s in template %s %s value",ix,name,msg),level+1)
end

local function encParameters(psT,name,level)
   if "table" ~= type(psT) then error(fmt("Template %s missing parameters",name),level) end
   for ix,pT in ipairs(psT) do
      local dt=DataTypes[slower(pT.type or "")]
      if nil == pT.value then paramErr("missing",ix,name,level) end
      if not dt then paramErr("unknown type",ix,name,level) end
      pT.type,pT[DataTypeNames[dt]]=dt,pT.value
      pT.value=nil
   end
   return psT
end


local function encTemplate(name,vT,level)
   if "table" ~= type(vT) then error(fmt("Template %s missing value",name),level) end
   vT.value=nil
   vT.is_definition = vT.isDefinition and true or false
   vT.isDefinition=nil
   if not vT.is_definition then
      if not vT.templateRef then error(fmt("Template ref. %s missing 'templateRef'",name or ""),level) end
      vT.template_ref=vT.templateRef
      vT.templateRef=nil
   end
   vT.parameters=encParameters(vT.parameters,name,level+1)
   vT.metrics=encMetrics(vT.metrics,name,level+1)
end

local function encDataset(name,vT,level)
local tt="table"
   if tt ~= type(vT) then error(fmt("Dataset %s not a table",name),level) end
   if tt ~= type(vT.columns) or tt ~= type(vT.types) or tt ~= type(vT.rows) then
      error(fmt("Dataset %s missing elements",name),level)
   end
   if #vT.columns ~= #vT.types then
      error(fmt("Dataset %s: different table lengths",name),level)
   end
   local types={}
   for ix,t in ipairs(vT.types) do
      local dt=DataTypes[slower(t)]
      if not dt then error(fmt("Dataset %s's type at index %d invalid",ix,name),level) end
      types[ix]=dt
   end
   vT.types=types
   local rows={}
   for rix,row in ipairs(vT.rows) do
      if tt ~= type(row) then error(fmt("Dataset %s's row at index %d invalid",name,rix),level) end
      if #vT.columns ~= #row then error(fmt("Invalid row len at %d in Dataset %s",rix,name),level) end
      local nrow={}
      for cix,v in ipairs(row) do
	 local dt=types[cix]
	 local c={}
	 c[DataTypeNames[dt]]=v
	 nrow[cix]=c
      end
      rows[rix]={elements=nrow}
   end
   vT.rows=rows
end

local function encMetricVal(dt,mT,level)
   local v=mT.value
   mT.value=nil
   local name=mT.name
   if not name then error("Metric missing name",level) end
   if nil == v then
      if not mT.is_null then error(fmt("Metric %s missing value",name),level) end
   elseif DataTypes.template==dt then
      encTemplate(name,v,level+1)
   elseif DataTypes.dataset==dt then
      encDataset(name,v,level+1)
   end
   -- Transform val to protobuf compat val.
   mT.datatype,mT[DataTypeNames[dt]]=dt,v
   mT.type,mT.value=nil,nil
   return v
end

encMetrics=function(msT,name,level)
   if "table" ~= type(msT) then error(fmt("Table %s missing metrics",name),level) end
   for ix,mT in pairs(msT) do
      if "table" == type(mT) then
	 local dt=DataTypes[slower(mT.type or "")]
	 if not dt then error(fmt("Invalid metric type at index %d in table %s",ix,name),level) end
	 encMetricVal(dt,mT,level+1)
	 if mT.properties then encPropertySet(mT.properties,level+1) end
      end
   end
   return msT
end

local function encode(pl,level)
   pl.timestamp=pl.timestamp or timestamp()
   encMetrics(pl.metrics,"metrics",level and (level+1) or 4)
   local b,e=pb.encode(PayloadNS,pl)
   if not b or 0==#b then
      trace("PB enc warning:", e or "encoded payload len is zero\n",ba.json.encode(pl))
   end
   return b
end

--------------------------- Decode ------------------------

local decMetrics -- forward decl.

local function decType(dt)
   local name=RDataTypes[dt]
   if not name then error("unsupported datatype",0) end
   return name
end

local function decSigned(v,dt)
   if v and dt and dt >= 1 and dt <= 3 then
      local range=2^(8*2^(dt-1))
      v=v%range
      if v >= range/2 then v=v-range end
      return math.tointeger(v) or v
   end
   return v
end

local function decPropertySet(psT)
   psT.keys,psT.values=psT.keys or {},psT.values or {}
   for _,p in ipairs(psT.values) do
      local v,dt=p.value,p.type
      if v then p.value,p[v]=decSigned(p[v],dt),nil end
      if p.value and DataTypes.propertyset==dt then
	 decPropertySet(p.value)
      elseif p.value and DataTypes.propertysetlist==dt then
	 p.value.propertyset=p.value.propertyset or {}
	 for _, p in ipairs(p.value.propertyset) do decPropertySet(p) end
      end
      p.type = decType(dt)
   end
end

local function decTemplate(vT)
   vT.isDefinition,vT.is_definition=vT.is_definition,nil
   vT.templateRef,vT.template_ref=vT.template_ref,nil
   vT.metrics,vT.parameters=vT.metrics or {},vT.parameters or {}
   decMetrics(vT.metrics)
   if vT.parameters then
      for _,p in ipairs(vT.parameters) do
	 p.type,p.value,p[p.value]=decType(p.type),decSigned(p[p.value],p.type),nil
      end
   end
end
local function decDataset(dsT)
   dsT.columns,dsT.types=dsT.columns or {},dsT.types or {}
   local rows={}
   for rix,row in ipairs(dsT.rows or {}) do
      row.elements=row.elements or {}
      for ix,v in ipairs(row.elements) do
	 row.elements[ix]=decSigned(v[v.value],dsT.types[ix])
      end
      rows[rix]=row.elements
   end
   dsT.rows=rows
   for ix,dt in ipairs(dsT.types) do dsT.types[ix]=decType(dt) end
end


decMetrics=function(msT)
   for _,m in ipairs(msT) do
      local v=m.value
      if v then m.value,m[v]=m[v],nil end
      local dt=m.datatype
      m.value=decSigned(m.value,dt)
      m.type,m.datatype=decType(dt),nil
      if m.value and DataTypes.template==dt then
	 decTemplate(m.value)
      elseif m.value and DataTypes.dataset==dt then
	 decDataset(m.value)
      end
      if m.properties then decPropertySet(m.properties) end
   end
end

------------------------------------------------------------------------
-- The Sparkplug protocol stack extends: https://realtimelogic.com/ba/doc/?url=MQTT.html
------------------------------------------------------------------------

-- lua-protobuf can stop at an incomplete tag and return the fields it
-- decoded so far. Check boundaries before decoding or dispatching commands.
local byte <const> = string.byte
local function varint(s,pos,last,bits)
   local n=0
   for shift=0,bits-1,7 do
      if pos>last then error("truncated protobuf varint",0) end
      local b=byte(s,pos)
      pos=pos+1
      if bits-shift<7 and b >= (1<<(bits-shift)) then
         error("protobuf varint overflow",0)
      end
      n=n | ((b & 127)<<shift)
      if b<128 then return pos,n end
   end
   error("invalid protobuf varint",0)
end

local function checkMessage(s,pos,last,kind,depth)
   if depth>16 then error("Sparkplug nesting limit exceeded",0) end
   while pos<=last do
      local tag
      pos,tag=varint(s,pos,last,32)
      local field,wire=tag>>3,tag & 7
      if field==0 then error("invalid protobuf field",0) end
      if wire==0 then
         pos=varint(s,pos,last,64)
      elseif wire==2 then
         local len
         pos,len=varint(s,pos,last,31)
         if len>last-pos+1 then error("truncated protobuf field",0) end
         -- Only descend into declared submessages. Bytes, strings and
         -- unknown length-delimited values can contain arbitrary data.
         local _,_,child=pb.field(kind,field)
         if child and child:sub(1,1)=="." then
            checkMessage(s,pos,pos+len-1,child,depth+1)
         end
         pos=pos+len
      elseif wire==1 or wire==5 then
         local len=wire==1 and 8 or 4
         if len>last-pos+1 then error("truncated protobuf field",0) end
         pos=pos+len
      else
         error("invalid Sparkplug wire type",0)
      end
   end
end

local function decodePayload(pl)
   checkMessage(pl,1,#pl,PayloadNS,0)
   local t,err=pb.decode(PayloadNS,pl)
   if t then
      t.metrics=t.metrics or {}
      decMetrics(t.metrics)
   end
   return t,err
end

local function decode(pl)
   assert(type(pl)=="string","string expected")
   local ok,t,err=pcall(decodePayload,pl)
   if not ok then return nil,t end
   return t,err
end

local createMqtt -- func, forward decl.


local function cloneT(t)
   local nt={}
   for k,v in pairs(t) do
      nt[k] = "table" == type(v) and cloneT(v) or v
   end
   return nt
end

local function metric(name, type, value, alias, ts) -- Create metric
   assert(DataTypes[slower(type)], "param 2: unknown type")
   local m={name=name,type=type,value=value,alias=alias,timestamp=ts or timestamp()}
   if nil == value then m.is_null = true end
   return m
end


-- Add bdSeq metric to NBIRTH,NDEATH messages
local function bdSeqMetric(self)
   return metric("bdSeq","Int64",self._bdSeqNum)
end

-- Create the NDEATH (MQTT Will) message
local function spWill(self)
   return {
      topic=self._fmtNTopic"NDEATH",
      payload=encode({metrics={bdSeqMetric(self)}}),
      qos=1
   }
end

-- Add 'seq' to NBIRTH and NDATA
local function addSeq(self, pl)
   local seq=self._nextSeq
   pl.seq=seq
   seq=seq+1
   self._nextSeq = seq <= 255 and seq or 0
   return pl
end



local SP = {}
SP.__index = SP

-- Stops the Sparkplug client
function SP:stop()
   -- Implementation
   if self._running then
      self._running,self._subscribeCntr=false,nil
      if self._mqtt.sock then self._mqtt.sock:close() end
      self._ev:emit"close"
      return true
   end
   return false
end
SP.close=SP.stop

-- Publishes Node Birth Certificate (NBIRTH)
function SP:publishNodeBirth(pl)
   assert(self._running,"client stopped")
   self._nextSeq=0 -- Reset sequence number
   pl=cloneT(pl)
   tinsert(pl.metrics,bdSeqMetric(self))
   self._mqtt:publish(self._fmtNTopic"NBIRTH",encode(addSeq(self,pl)))
end

-- Publishes Device Birth Certificate (DBIRTH)
function SP:publishDeviceBirth(devId, pl)
   assert(self._running,"client stopped")
   self._mqtt:publish(self._fmtDTopic("DBIRTH",devId),encode(addSeq(self,cloneT(pl))))
end

-- Publishes Node Data (NDATA)
function SP:publishNodeData(pl)
   assert(self._running,"client stopped")
   self._mqtt:publish(self._fmtNTopic"NDATA",encode(addSeq(self,cloneT(pl))))
end

-- Publishes Device Data (DDATA)
function SP:publishDeviceData(devId, pl)
   assert(self._running,"client stopped")
   self._mqtt:publish(self._fmtDTopic("DDATA",devId),encode(addSeq(self,cloneT(pl))))
end

-- Publishes Device Death Certificate (DDEATH)
function SP:publishDeviceDeath(devId, pl)
   assert(self._running,"client stopped")
   pl=cloneT(pl)
   pl.metrics={}
   self._mqtt:publish(self._fmtDTopic("DDEATH",devId),encode(addSeq(self,pl)))
end

-- Event handler setup
function SP:on(event, callback)
   self._ev:on(event,callback)
end

-- NCMD or DCMD
local function decodePl(self,pl,type)
   local t,err=decode(pl)
   if not t then
      self._ev:emit("error",fmt("Cannot decode %s: %s",type,err))
   end
   return t
end

local nodeCtrl={
   ["Node Control/Rebirth"]="birth",
   ["Node Control/Reboot"]="reboot"
}

-- NCMD
local function manageNCmd(self,_,pl)
   pl=decodePl(self,pl,"NCMD")
   if pl then
      local ms={}
      for _,m in ipairs(pl.metrics) do
	 local evn=nodeCtrl[m.name]
	 if evn then
	    if m.type=="boolean" and m.value==true then self._ev:emit(evn,m) end
	 else
	    tinsert(ms,m)
	 end
      end
      pl.metrics=ms
      self._ev:emit("ncmd",pl)
   end
end

-- DCMD
local function manageDCmd(self,iter,pl)
   iter() -- Skip node
   local devId=iter()
   if devId then
      pl=decodePl(self,pl,"DCMD")
      if pl then self._ev:emit("dcmd",devId,pl) end
   else
      self._ev:emit("error","Received invalid DCMD")
   end
end

-- STATE
local function manageState(self,_,pl,groupID)
   self._ev:emit("state",groupID,pl)
end

local messageTypesT={
   NCMD=manageNCmd,
   DCMD=manageDCmd,
   STATE=manageState
}

-- STATE, NCMD, and DCMD
local function onPub(self,topic,pl)
   local iter=topic:gmatch"([^/]+)"
   iter() -- Skip ver
   local state=iter() -- STATE or groupID
   local groupID=iter() -- Only for STATE
   local manage=messageTypesT[state == "STATE" and state or groupID]
   if manage then
      manage(self,iter,pl,groupID)
   else
      self._ev:emit("error",fmt("Received unknown command %s",topic))
   end
end

local function onsuback(self,topic,reason) -- Check the MQTT subscribe status
   if not self._subscribeCntr then return end
   if reason and 0x80 <= reason then
      self._subscribeCntr=nil
      self._mqtt.sock:close() -- Let the MQTT receive loop reconnect.
      self._ev:emit("error",fmt("Subscribe failed for %s, reasons: %d", topic, reason),reason)
      return
   end
   self._subscribeCntr=self._subscribeCntr+1
   if 3 == self._subscribeCntr then
      self._ev:emit"birth"
      self._ev:emit"connect"
   end
end


local function onstatus(self,type,code,status)
   if not self._running then return false end
   local ev,mqtt=self._ev,self._mqtt
   if "mqtt" == type then
      if "protocolerror" == code and nil ~= mqtt.recbta then -- recbta: if mqtt5 client
	 createMqtt(self,false)--Downgrade MQTT V.
	 return false
      end
      if "connect" == code and 0 == status.reasoncode then
	 self._connected,self._subscribeCntr=true,0
	 local function subscribe(topic)
	    mqtt:subscribe(topic,function(t,p) onsuback(self,topic,p or t) end,{qos=1})
	 end
	 subscribe(self._fmtNTopic"NCMD")
	 subscribe(self._fmtNTopic"DCMD".."/#")
	 subscribe("spBv1.0/STATE/#")
	 return self._running
      end
   end
   if "sysshutdown" == code then
      ev:emit"offline"
      return false
   end
   if "socketreadfailed" == code and not self._connected and nil ~= mqtt.recbta then
      createMqtt(self,false)--Downgrade MQTT V.
      return false
   end
   ev:emit("error",code,status and status.reasoncode)
   if self._connected then
      self._connected=false
      ev:emit"offline"
      if self._running then
	 self._bdSeqNum=self._bdSeqNum+1
	 mqtt:setwill(spWill(self))
	 ev:emit"reconnect"
      end
   end
   return self._running
end

createMqtt=function(self,useMqtt5)
   self._mqtt=require(useMqtt5 and "mqttc" or "mqtt3c").create(self._addr,
      function(...) return onstatus(self,...) end,function(...) return onPub(self,...) end,self._op)
end

local function create(addr,groupId,nodeName,op)
   assert("string"==type(groupId) and
	  "string"==type(nodeName) and
	     (not op or "table"==type(op)), "Incorrect args")
   op=cloneT(op or {})
   local self = {
      _ev=require"EventEmitter".create(),
      _op=op,
      _addr=addr,
      _connected=false,
      _running=true,
      _bdSeqNum=0,
      _nextSeq=0,
      _fmtNTopic=function(msgType)
	 return fmt("%s/%s/%s/%s","spBv1.0",groupId,msgType,nodeName) end,
      _fmtDTopic=function(msgType,deviceId)
	 return fmt("%s/%s/%s/%s/%s","spBv1.0",groupId,msgType,nodeName,deviceId) end
   }
   op.will=spWill(self)
   op.recbta=false
   createMqtt(self,true)
   setmetatable(self, SP)
   return self
end

return {
   create=create,
   metric=metric,
   encode=function(pl)
      pl=cloneT(pl)
      pl.seq=pl.seq or 0
      encMetrics(pl.metrics,"metrics",3)
      return pl,pb.encode(PayloadNS,pl)
   end,
   decode=decode
}
