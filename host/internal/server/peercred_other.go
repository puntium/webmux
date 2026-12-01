//go:build !linux

package server

import "net"

// peerPid: SO_PEERCRED is Linux's; elsewhere the peer is not identified.
func peerPid(net.Conn) int { return 0 }
