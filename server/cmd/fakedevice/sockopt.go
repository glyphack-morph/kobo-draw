package main

import "syscall"

// broadcastOption sets SO_BROADCAST on a socket.
func broadcastOption(fd uintptr) error {
	return syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_BROADCAST, 1)
}
