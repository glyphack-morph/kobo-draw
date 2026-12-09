package main

import "testing"

func TestNoDiscoveryFlag(t *testing.T) {
	if cfg, _ := parseServeFlags(nil); cfg.NoDiscovery {
		t.Fatal("discovery is off by default")
	}
	if cfg, _ := parseServeFlags([]string{"-no-discovery"}); !cfg.NoDiscovery {
		t.Fatal("-no-discovery does not turn discovery off")
	}
}
