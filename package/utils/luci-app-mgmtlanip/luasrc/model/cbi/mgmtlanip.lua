-- Copyright 2026
-- Licensed to the public under the Apache License 2.0.

local uci = require "luci.model.uci".cursor()
local sys = require "luci.sys"

-- Protocols that only provide IPv6 connectivity (wan6 and friends).
local ipv6_protos = {
	dhcpv6      = true,
	["6in4"]    = true,
	["6to4"]    = true,
	["6rd"]     = true,
	["6relayd"] = true,
	aiccu       = true,
	hnet        = true
}

-- Loopback and IPv6 logical interfaces must never be offered: the service
-- can only maintain an IPv4 address on a real IPv4 L3 device.
local function excluded_name(name)
	local n = name:lower()
	return n:match("^loopback") ~= nil       -- loopback, loopback0, ...
		or name:match("6$") ~= nil           -- lan6, wan6, wwan6, ...
		or n:find("v6", 1, true) ~= nil      -- wan_v6, ipv6tun, ...
end

local function ipv4_interface(s)
	local name = s[".name"]
	if type(name) ~= "string" or name == "" or excluded_name(name) then
		return false
	end

	local dev   = tostring(s.device or s.ifname or "")
	local ip    = tostring(s.ipaddr or "")
	local proto = tostring(s.proto or "")

	-- A renamed loopback: by device name or by 127.0.0.0/8 address.
	if dev == "lo" or dev:match("^lo[%.:/]") or ip:match("^127%.") then
		return false
	end

	-- IPv6-only protocols, even when the interface name has no "6" in it.
	if ipv6_protos[proto] then
		return false
	end

	return true
end

local function logical_interfaces()
	local list, seen, blocked = {}, {}, {}

	uci:foreach("network", "interface", function(s)
		local name = s[".name"]
		if type(name) == "string" and name ~= "" then
			if ipv4_interface(s) then
				if not seen[name] then
					seen[name] = true
					list[#list + 1] = name
				end
			else
				blocked[name] = true
			end
		end
	end)
	table.sort(list)

	return list, seen, blocked
end

local function config_value(name)
	local value

	uci:foreach("mgmtlanip", "mgmtlanip", function(s)
		if value == nil then
			value = s[name]
		end
	end)

	return value
end

local function iface_option(section, tab, name, fallback)
	local o = section:taboption(tab, ListValue, name,
		translate("Logical interface name"),
		translate("UCI logical interface name, e.g. lan or wan. The service resolves it to the real L3 device through netifd."))
	local list, seen, blocked = logical_interfaces()
	local cur = config_value(name)

	for _, ifname in ipairs(list) do
		o:value(ifname, ifname)
	end

	-- Only keep a configured value that is usable but missing from network.
	-- Filtered interfaces must not be offered again as a fallback choice.
	if cur and cur ~= "" and not seen[cur] and not blocked[cur]
		and not excluded_name(cur) then
		o:value(cur, cur)
		seen[cur] = true
	end
	if not seen[fallback] then
		o:value(fallback, fallback)
	end

	o.default = fallback
	o.rmempty = false

	return o
end

local function addr_option(section, tab, name, title, fallback)
	local o = section:taboption(tab, Value, name, title)

	o.datatype = "ip4addr"
	o.default = fallback
	o.rmempty = false

	return o
end

m = Map("mgmtlanip", translate("Management LAN IP"),
	translate("Maintain an additional management IPv4 address on LAN and WAN logical interfaces. Interface names must be UCI logical names such as lan or wan, not Linux device names such as br-lan or eth1."))

s = m:section(TypedSection, "mgmtlanip")
s:tab("general", translate("General Settings"))
s:tab("lan", translate("LAN Interface"))
s:tab("wan", translate("WAN Interface"))
s.addremove = false
s.anonymous = true

o = s:taboption("general", Flag, "disabled", translate("Enable service"))
o.enabled = "0"
o.disabled = "1"
o.default = o.enabled
o.rmempty = false

o = s:taboption("general", Value, "second",
	translate("Polling interval (seconds)"),
	translate("How often the service checks and fixes the management addresses. Minimum 10 seconds."))
o.datatype = "range(10,3600)"
o.default = "10"
o.rmempty = false

o = s:taboption("general", Flag, "respawn",
	translate("Respawn on crash"),
	translate("Let procd restart the service if it exits unexpectedly."))
o.default = o.enabled
o.rmempty = false

o = s:taboption("general", DummyValue, "_status", translate("Service Status"))
function o.cfgvalue(self, section)
	if sys.call("pidof mgmtlanip >/dev/null 2>&1") == 0 then
		return translate("Running")
	end
	return translate("Stopped")
end

iface_option(s, "lan", "interface_br_name", "lan")
o = s:taboption("lan", Value, "interface_br_index",
	translate("Alias index"),
	translate("Index used for the address label, e.g. 0 produces <device>:0."))
o.datatype = "uinteger"
o.default = "0"
o.rmempty = false
addr_option(s, "lan", "ipv4_br_address", translate("IPv4 address"), "192.168.111.1")
addr_option(s, "lan", "ipv4_br_netmask", translate("IPv4 netmask"), "255.255.255.0")

iface_option(s, "wan", "interface_wan_name", "wan")
o = s:taboption("wan", Value, "interface_wan_index",
	translate("Alias index"),
	translate("Index used for the address label, e.g. 0 produces <device>:0."))
o.datatype = "uinteger"
o.default = "0"
o.rmempty = false
addr_option(s, "wan", "ipv4_wan_address", translate("IPv4 address"), "192.168.0.6")
addr_option(s, "wan", "ipv4_wan_netmask", translate("IPv4 netmask"), "255.255.255.0")

m.on_after_commit = function()
	sys.call("/etc/init.d/mgmtlanip reload >/dev/null 2>&1")
end

return m
