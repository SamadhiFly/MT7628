#!/bin/sh
#filename: mgmtlanip.sh

TAGNAME="mgmtlanip"

logg()
{
	echo "$*" | logger -s -p user.debug -t "$TAGNAME"
}

###

# Global Variable Definition
DISABLED=1
SECOND=10
INTERFACE_BR_NAME='lan'
INTERFACE_BR_INDEX='0'
IPV4_BR_ADDRESS='192.168.111.1'
IPV4_BR_NETMASK='255.255.255.0'
INTERFACE_WAN_NAME='wan'
INTERFACE_WAN_INDEX='0'
IPV4_WAN_ADDRESS='192.168.0.6'
IPV4_WAN_NETMASK='255.255.255.0'

_sane_interval()
{
	local v="$1"
	case "$v" in
		''|*[!0-9]*|0) v=10 ;;
		*) [ ${#v} -le 4 ] && [ "$v" -ge 10 ] && [ "$v" -le 3600 ] || v=10 ;;
	esac
	echo "$v"
}

_uci_get()
{
	uci -q get "mgmtlanip.@mgmtlanip[-1].$1" 2>/dev/null
}

create_mgmtlanip_config()
{
	: > /etc/config/mgmtlanip
	uci -q batch <<-EOF >/dev/null
		add mgmtlanip mgmtlanip
		set mgmtlanip.@mgmtlanip[-1].disabled='0'
		set mgmtlanip.@mgmtlanip[-1].second='10'
		set mgmtlanip.@mgmtlanip[-1].respawn='1'
		set mgmtlanip.@mgmtlanip[-1].interface_br_name='lan'
		set mgmtlanip.@mgmtlanip[-1].interface_br_index='0'
		set mgmtlanip.@mgmtlanip[-1].ipv4_br_address='192.168.111.1'
		set mgmtlanip.@mgmtlanip[-1].ipv4_br_netmask='255.255.255.0'
		set mgmtlanip.@mgmtlanip[-1].interface_wan_name='wan'
		set mgmtlanip.@mgmtlanip[-1].interface_wan_index='0'
		set mgmtlanip.@mgmtlanip[-1].ipv4_wan_address='192.168.0.6'
		set mgmtlanip.@mgmtlanip[-1].ipv4_wan_netmask='255.255.255.0'
		commit mgmtlanip
	EOF
}

get_mgmtlanip_config()
{
	local v

	v="$( _uci_get disabled )"
	DISABLED="${v:-1}"
	v="$( _uci_get second )"
	SECOND="$( _sane_interval "$v" )"
	v="$( _uci_get interface_br_name )"
	INTERFACE_BR_NAME="${v:-lan}"
	v="$( _uci_get interface_br_index )"
	INTERFACE_BR_INDEX="${v:-0}"
	v="$( _uci_get ipv4_br_address )"
	IPV4_BR_ADDRESS="${v:-192.168.111.1}"
	v="$( _uci_get ipv4_br_netmask )"
	IPV4_BR_NETMASK="${v:-255.255.255.0}"
	v="$( _uci_get interface_wan_name )"
	INTERFACE_WAN_NAME="${v:-wan}"
	v="$( _uci_get interface_wan_index )"
	INTERFACE_WAN_INDEX="${v:-0}"
	v="$( _uci_get ipv4_wan_address )"
	IPV4_WAN_ADDRESS="${v:-192.168.0.6}"
	v="$( _uci_get ipv4_wan_netmask )"
	IPV4_WAN_NETMASK="${v:-255.255.255.0}"
}

###

_fix_mgmtlanip()
{
	local dev="$1" idx="$2" addr="$3" netm="$4"
	local ipcalc prefix brd label out labels ifname need_add del_failed

	[ -n "$dev" ] && [ -n "$addr" ] && [ -n "$netm" ] || return 0
	case "$idx" in
		''|*[!0-9]*)
			logg "* invalid index '$idx' for $dev, skip."
			return 0
			;;
	esac

	ipcalc="$( /bin/ipcalc.sh "$addr" "$netm" 2>/dev/null )"
	prefix="$( printf '%s\n' "$ipcalc" | sed -n 's/^PREFIX=//p' )"
	brd="$( printf '%s\n' "$ipcalc" | sed -n 's/^BROADCAST=//p' )"
	[ -n "$prefix" ] && [ -n "$brd" ] || {
		logg "* ipcalc failed for $addr/$netm, skip."
		return 0
	}

	label="${dev}:${idx}"
	if [ ${#label} -gt 15 ]; then
		logg "* label $label exceeds IFNAMSIZ, skip."
		return 0
	fi

	out="$( ip -4 addr show dev "$dev" 2>/dev/null )" || return 0
	[ -n "$out" ] || return 0

	labels="$( printf '%s\n' "$out" | awk -v ip="$addr/$prefix" '$1 == "inet" && $2 == ip { print $NF }' )"

	need_add=1
	del_failed=0
	for ifname in $labels; do
		[ -n "$ifname" ] || continue
		if [ "$ifname" = "$label" ]; then
			need_add=0
			continue
		fi
		if [ "$ifname" = "$dev" ]; then
			need_add=0
			logg "* $addr/$prefix is primary on $dev, keep it (cannot migrate to $label)."
			continue
		fi
		if ip -4 addr del "$addr/$prefix" dev "$dev" label "$ifname" 2>/dev/null; then
			logg "* removed $addr/$prefix from $dev label $ifname"
		else
			logg "* failed to remove $addr/$prefix from $dev label $ifname"
			del_failed=1
		fi
	done

	[ "$del_failed" = "1" ] && return 0
	[ "$need_add" = "0" ] && return 0

	if ip -4 addr add "$addr/$prefix" brd "$brd" dev "$dev" label "$label" 2>/dev/null; then
		logg "* added $addr/$prefix on $dev label $label"
	else
		logg "* failed to add $addr/$prefix on $dev label $label"
	fi

	return 0
}

###

_fix_mgmtlanip_by_iface()
{
	local iface="$1" idx="$2" addr="$3" mask="$4"
	local status up dev

	[ -n "$iface" ] || return 0
	status="$( ifstatus "$iface" 2>/dev/null )"
	[ -n "$status" ] || return 0

	up="$( printf '%s\n' "$status" | jsonfilter -q -e '@.up' )"
	case "$up" in
		true|1) ;;
		*) return 0 ;;
	esac

	dev="$( printf '%s\n' "$status" | jsonfilter -q -e '@.l3_device' )"
	[ -n "$dev" ] || return 0

	_fix_mgmtlanip "$dev" "$idx" "$addr" "$mask"
}


### ( Main )

mgmtlanip_main()
{
	[ -f /etc/config/mgmtlanip ] || create_mgmtlanip_config
	[ -f /etc/config/mgmtlanip ] && get_mgmtlanip_config

	if [ "$DISABLED" = "1" ]; then
		return 0
	fi

	_fix_mgmtlanip_by_iface "$INTERFACE_BR_NAME" "$INTERFACE_BR_INDEX" "$IPV4_BR_ADDRESS" "$IPV4_BR_NETMASK"
	_fix_mgmtlanip_by_iface "$INTERFACE_WAN_NAME" "$INTERFACE_WAN_INDEX" "$IPV4_WAN_ADDRESS" "$IPV4_WAN_NETMASK"

	return 0
}


SECOND=10
[ $# -eq 1 ] && SECOND="$( _sane_interval "$1" )"
while true
do
	mgmtlanip_main
	sleep "$SECOND"
done

exit 0

### ( End )
