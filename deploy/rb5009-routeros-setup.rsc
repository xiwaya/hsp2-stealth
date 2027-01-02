# ==============================================================================
# MikroTik RB5009 (RouterOS 7.26rc4+) - HSP v2 One-Click Fetch & Install Script
# ==============================================================================
# Target verified hardware:
#   - RouterOS 7.26rc4 (RB5009UG+S+, arm64)
#   - External disk: usb1 (480GB USB 3.1)
#   - Existing bridge: bridge-hsp (172.17.0.1/24)
#   - New isolated veth: veth-hspv2 (172.17.0.20/24, fd17:88::20/64)
#     (leaves existing veth-hsp2 @ 172.17.0.4 and veth-trojan2 @ 172.17.0.5 untouched!)
#
# Zero-secret design:
#   - Downloads binary-only hsp2-server-arm64.tar from GitHub Release (NO PSKs online!)
#   - On first boot, hsp2-stealth generates brand-new local 256-bit PSKs directly
#     into usb1/hsp2/config/server.toml and usb1/hsp2/config/pairing-uris.txt
#     and prints your Galaxy S23 & Pixel 9 Pro pairing URIs in this Terminal.
# ==============================================================================

{
  # ----------------------------------------------------------------------------
  # 1. Config variables (pure ASCII for safe WinBox Terminal paste)
  # ----------------------------------------------------------------------------
  :local diskPrefix  "usb1"
  :local tarUrl      "https://raw.githubusercontent.com/xiwaya/hsp2-stealth/v2.3.8/releases/v2.3.8/hsp2-server-arm64.tar"
  :local bridgeName  "bridge-hsp"
  :local vethName    "veth-hspv2"
  :local ctrName     "hsp2-stealth"
  :local ctrComment  "HSP v2 Multi-Algo Core"
  :local mountList   "MOUNT_HSPV2"
  :local envList     "ENV_HSPV2"
  :local wanList     "WAN"

  :local ctrIp4      "172.17.0.20"
  :local gwIp4       "172.17.0.1"
  :local ctrIp6      "fd17:88::20"
  :local gwIp6       "fd17:88::1"

  :local publicHost  "sunday.network"
  :local realityPort "24443"
  :local xhttpPort   "24480"
  :local dnsServer   "192.168.88.1"
  :local enableIpv6  true

  :local tarFile     ($diskPrefix . "/hsp2-server-arm64-v2.3.8.tar")
  :local cfgDir      ($diskPrefix . "/hsp2/config")
  :local urisFile    ($cfgDir . "/pairing-uris.txt")
  :local rootDir     ($diskPrefix . "/hsp2/rootfs")
  :local bothPorts   ($realityPort . "," . $xhttpPort)

  :put "[HSP2] Starting RB5009 7.26rc4 one-click setup..."

  # ----------------------------------------------------------------------------
  # 2. Pre-flight checks: container package, DNS, logging
  # ----------------------------------------------------------------------------
  :if ([:len [/system package find where name="container" disabled=no]] = 0) do={
    :put "[HSP2][ERROR] container package is missing or disabled."
    :put "  Install container-<version>-arm64.npk and run: /system device-mode update container=yes"
    :error "container package not enabled"
  }

  :if ([/ip dns get allow-remote-requests] = false) do={
    :put "[HSP2][WARN] /ip dns allow-remote-requests is NO; container DNS via 192.168.88.1:53 may fail."
  }

  :if ([:len [/system logging find where topics="container"]] = 0) do={
    :do {
      /system logging add topics=container action=memory
    } on-error={
      :put "[HSP2][WARN] Could not add container logging topic (non-fatal)."
    }
  }

  # ----------------------------------------------------------------------------
  # 3. Download binary-only ARM64 image tar via /tool fetch if missing
  # ----------------------------------------------------------------------------
  :local tarExists (([:len [/file find where name=$tarFile]] > 0) || ([:len [/file find where name=("/" . $tarFile)]] > 0))
  :if (!$tarExists) do={
    :put ("[HSP2] Downloading " . $tarUrl . " -> " . $tarFile)
    /tool fetch url=$tarUrl dst-path=$tarFile check-certificate=yes http-max-redirect-count=5 idle-timeout=30s
    :delay 1s
    :set tarExists (([:len [/file find where name=$tarFile]] > 0) || ([:len [/file find where name=("/" . $tarFile)]] > 0))
    :if (!$tarExists) do={
      :put ("[HSP2][ERROR] Fetch finished but file not found: " . $tarFile)
      :error ("missing " . $tarFile)
    }
    :put "[HSP2] Download OK."
  } else={
    :put ("[HSP2] Using existing tar: " . $tarFile)
  }

  # ----------------------------------------------------------------------------
  # 4. Network: reuse bridge-hsp (172.17.0.1/24), add ULA IPv6 gw & veth-hspv2
  # ----------------------------------------------------------------------------
  :if ([:len [/interface bridge find where name=$bridgeName]] = 0) do={
    /interface bridge add name=$bridgeName comment="HSP2: container bridge"
    :put ("[HSP2] Created bridge: " . $bridgeName)
  }

  :if ([:len [/ip address find where interface=$bridgeName address=($gwIp4 . "/24")]] = 0) do={
    /ip address add address=($gwIp4 . "/24") interface=$bridgeName comment="HSP2: gw IPv4"
    :put ("[HSP2] Added IPv4 gateway " . $gwIp4 . "/24 on " . $bridgeName)
  }

  :if ($enableIpv6) do={
    :do {
      :if ([:len [/ipv6 address find where interface=$bridgeName address=($gwIp6 . "/64")]] = 0) do={
        /ipv6 address add address=($gwIp6 . "/64") interface=$bridgeName advertise=no comment="HSP2: gw IPv6"
        :put ("[HSP2] Added IPv6 gateway " . $gwIp6 . "/64 on " . $bridgeName)
      }
    } on-error={
      :put "[HSP2][WARN] IPv6 package disabled or address add failed; continuing."
    }
  }

  :if ([:len [/interface veth find where name=$vethName]] = 0) do={
    :if ($enableIpv6) do={
      /interface veth add name=$vethName address=($ctrIp4 . "/24," . $ctrIp6 . "/64") gateway=$gwIp4 gateway6=$gwIp6 comment="HSP2: veth dual-stack"
    } else={
      /interface veth add name=$vethName address=($ctrIp4 . "/24") gateway=$gwIp4 comment="HSP2: veth IPv4"
    }
    :put ("[HSP2] Created veth: " . $vethName)
  }

  :if ([:len [/interface bridge port find where bridge=$bridgeName interface=$vethName]] = 0) do={
    /interface bridge port add bridge=$bridgeName interface=$vethName comment="HSP2: veth port"
    :put ("[HSP2] Attached " . $vethName . " to " . $bridgeName)
  }

  # ----------------------------------------------------------------------------
  # 5. IPv4 NAT, filter, container DNS :53 accept, MTel PPPoE MSS clamp
  # ----------------------------------------------------------------------------
  :if ([:len [/ip firewall nat find where comment="HSP2: v4 dstnat Reality"]] = 0) do={
    /ip firewall nat add chain=dstnat dst-address-type=local protocol=tcp dst-port=$realityPort \
      action=dst-nat to-addresses=$ctrIp4 to-ports=$realityPort comment="HSP2: v4 dstnat Reality"
  }
  :if ([:len [/ip firewall nat find where comment="HSP2: v4 dstnat XHTTP"]] = 0) do={
    /ip firewall nat add chain=dstnat dst-address-type=local protocol=tcp dst-port=$xhttpPort \
      action=dst-nat to-addresses=$ctrIp4 to-ports=$xhttpPort comment="HSP2: v4 dstnat XHTTP"
  }
  :if ([:len [/ip firewall nat find where comment="HSP2: v4 srcnat masq"]] = 0) do={
    /ip firewall nat add chain=srcnat src-address=($ctrIp4 . "/32") \
      action=masquerade comment="HSP2: v4 srcnat masq"
  }

  :local v4DropFwd [/ip firewall filter find where chain=forward action=drop]
  :if ([:len [/ip firewall filter find where comment="HSP2: v4 allow dstnat"]] = 0) do={
    :if ([:len $v4DropFwd] > 0) do={
      /ip firewall filter add chain=forward connection-nat-state=dstnat dst-address=$ctrIp4 \
        protocol=tcp dst-port=$bothPorts action=accept comment="HSP2: v4 allow dstnat" place-before=($v4DropFwd->0)
    } else={
      /ip firewall filter add chain=forward connection-nat-state=dstnat dst-address=$ctrIp4 \
        protocol=tcp dst-port=$bothPorts action=accept comment="HSP2: v4 allow dstnat"
    }
  }
  :if ([:len [/ip firewall filter find where comment="HSP2: v4 allow egress"]] = 0) do={
    :if ([:len $v4DropFwd] > 0) do={
      /ip firewall filter add chain=forward in-interface=$bridgeName src-address=($ctrIp4 . "/32") \
        action=accept comment="HSP2: v4 allow egress" place-before=($v4DropFwd->0)
    } else={
      /ip firewall filter add chain=forward in-interface=$bridgeName src-address=($ctrIp4 . "/32") \
        action=accept comment="HSP2: v4 allow egress"
    }
  }

  :local v4DropIn [/ip firewall filter find where chain=input action=drop in-interface-list="!LAN"]
  :if ([:len $v4DropIn] = 0) do={
    :set v4DropIn [/ip firewall filter find where chain=input action=drop]
  }
  :if ([:len [/ip firewall filter find where comment="HSP2: v4 allow DNS UDP"]] = 0) do={
    :if ([:len $v4DropIn] > 0) do={
      /ip firewall filter add chain=input in-interface=$bridgeName protocol=udp dst-port=53 \
        action=accept comment="HSP2: v4 allow DNS UDP" place-before=($v4DropIn->0)
    } else={
      /ip firewall filter add chain=input in-interface=$bridgeName protocol=udp dst-port=53 \
        action=accept comment="HSP2: v4 allow DNS UDP"
    }
  }
  :if ([:len [/ip firewall filter find where comment="HSP2: v4 allow DNS TCP"]] = 0) do={
    :if ([:len $v4DropIn] > 0) do={
      /ip firewall filter add chain=input in-interface=$bridgeName protocol=tcp dst-port=53 \
        action=accept comment="HSP2: v4 allow DNS TCP" place-before=($v4DropIn->0)
    } else={
      /ip firewall filter add chain=input in-interface=$bridgeName protocol=tcp dst-port=53 \
        action=accept comment="HSP2: v4 allow DNS TCP"
    }
  }

  :if ([:len [/ip firewall mangle find where comment="HSP2: MTel PPPoE v4 MSS clamp"]] = 0) do={
    /ip firewall mangle add chain=forward out-interface-list=$wanList protocol=tcp tcp-flags=syn \
      tcp-mss=1453-65535 action=change-mss new-mss=clamp-to-pmtu comment="HSP2: MTel PPPoE v4 MSS clamp"
  }

  # ----------------------------------------------------------------------------
  # 6. IPv6 NAT66 (singular to-address=), filter, DNS :53, MSS clamp
  # ----------------------------------------------------------------------------
  :if ($enableIpv6) do={
    :do {
      :if ([:len [/ipv6 firewall nat find where comment="HSP2: v6 dstnat Reality"]] = 0) do={
        /ipv6 firewall nat add chain=dstnat dst-address-type=local protocol=tcp dst-port=$realityPort \
          action=dst-nat to-address=($ctrIp6 . "/128") to-ports=$realityPort comment="HSP2: v6 dstnat Reality"
      }
      :if ([:len [/ipv6 firewall nat find where comment="HSP2: v6 dstnat XHTTP"]] = 0) do={
        /ipv6 firewall nat add chain=dstnat dst-address-type=local protocol=tcp dst-port=$xhttpPort \
          action=dst-nat to-address=($ctrIp6 . "/128") to-ports=$xhttpPort comment="HSP2: v6 dstnat XHTTP"
      }
      :if ([:len [/ipv6 firewall nat find where comment="HSP2: v6 srcnat masq"]] = 0) do={
        /ipv6 firewall nat add chain=srcnat src-address=($ctrIp6 . "/128") \
          action=masquerade comment="HSP2: v6 srcnat masq"
      }

      :local v6DropFwd [/ipv6 firewall filter find where chain=forward action=drop]
      :if ([:len [/ipv6 firewall filter find where comment="HSP2: v6 allow dstnat"]] = 0) do={
        :if ([:len $v6DropFwd] > 0) do={
          /ipv6 firewall filter add chain=forward connection-nat-state=dstnat dst-address=($ctrIp6 . "/128") \
            protocol=tcp dst-port=$bothPorts action=accept comment="HSP2: v6 allow dstnat" place-before=($v6DropFwd->0)
        } else={
          /ipv6 firewall filter add chain=forward connection-nat-state=dstnat dst-address=($ctrIp6 . "/128") \
            protocol=tcp dst-port=$bothPorts action=accept comment="HSP2: v6 allow dstnat"
        }
      }
      :if ([:len [/ipv6 firewall filter find where comment="HSP2: v6 allow egress"]] = 0) do={
        :if ([:len $v6DropFwd] > 0) do={
          /ipv6 firewall filter add chain=forward in-interface=$bridgeName src-address=($ctrIp6 . "/128") \
            action=accept comment="HSP2: v6 allow egress" place-before=($v6DropFwd->0)
        } else={
          /ipv6 firewall filter add chain=forward in-interface=$bridgeName src-address=($ctrIp6 . "/128") \
            action=accept comment="HSP2: v6 allow egress"
        }
      }

      :local v6DropIn [/ipv6 firewall filter find where chain=input action=drop in-interface-list="!LAN"]
      :if ([:len $v6DropIn] = 0) do={
        :set v6DropIn [/ipv6 firewall filter find where chain=input action=drop]
      }
      :if ([:len [/ipv6 firewall filter find where comment="HSP2: v6 allow DNS UDP"]] = 0) do={
        :if ([:len $v6DropIn] > 0) do={
          /ipv6 firewall filter add chain=input in-interface=$bridgeName protocol=udp dst-port=53 \
            action=accept comment="HSP2: v6 allow DNS UDP" place-before=($v6DropIn->0)
        } else={
          /ipv6 firewall filter add chain=input in-interface=$bridgeName protocol=udp dst-port=53 \
            action=accept comment="HSP2: v6 allow DNS UDP"
        }
      }
      :if ([:len [/ipv6 firewall filter find where comment="HSP2: v6 allow DNS TCP"]] = 0) do={
        :if ([:len $v6DropIn] > 0) do={
          /ipv6 firewall filter add chain=input in-interface=$bridgeName protocol=tcp dst-port=53 \
            action=accept comment="HSP2: v6 allow DNS TCP" place-before=($v6DropIn->0)
        } else={
          /ipv6 firewall filter add chain=input in-interface=$bridgeName protocol=tcp dst-port=53 \
            action=accept comment="HSP2: v6 allow DNS TCP"
        }
      }

      :if ([:len [/ipv6 firewall mangle find where comment="HSP2: MTel PPPoE v6 MSS clamp"]] = 0) do={
        /ipv6 firewall mangle add chain=forward out-interface-list=$wanList protocol=tcp tcp-flags=syn \
          tcp-mss=1433-65535 action=change-mss new-mss=clamp-to-pmtu comment="HSP2: MTel PPPoE v6 MSS clamp"
      }
      :put "[HSP2] IPv6 NAT66, filter & MSS clamp configured."
    } on-error={
      :put "[HSP2][WARN] IPv6 firewall rule step failed (check if IPv6 is enabled)."
    }
  }

  # ----------------------------------------------------------------------------
  # 7. RouterOS 7.26rc4 native envs, mount & container add
  # ----------------------------------------------------------------------------
  :if ([:len [/container envs find where list=$envList key="HSP2_HOST"]] = 0) do={
    /container envs add list=$envList key="HSP2_HOST" value=$publicHost
  }
  :if ([:len [/container envs find where list=$envList key="HSP2_REALITY_PORT"]] = 0) do={
    /container envs add list=$envList key="HSP2_REALITY_PORT" value=$realityPort
  }
  :if ([:len [/container envs find where list=$envList key="HSP2_XHTTP_PORT"]] = 0) do={
    /container envs add list=$envList key="HSP2_XHTTP_PORT" value=$xhttpPort
  }

  :if ([:len [/container mounts find where list=$mountList dst="/config"]] = 0) do={
    /container mounts add list=$mountList src=$cfgDir dst="/config"
    :put ("[HSP2] Created mount list: " . $mountList)
  }

  :local ctrIds [/container find where name=$ctrName]
  :if ([:len $ctrIds] > 0) do={
    :local curFile [/container get ($ctrIds->0) file]
    :if ($curFile != $tarFile) do={
      :put ("[HSP2] Upgrading container from " . $curFile . " -> " . $tarFile . " (preserving /config)...")
      :do { /container stop $ctrIds } on-error={}
      :for j from=1 to=15 do={
        :if ([:len [/container find where name=$ctrName running=yes]] > 0) do={
          :delay 1s
        }
      }
      :delay 1s
      /container remove $ctrIds
      :delay 1s
      :set ctrIds [/container find where name=$ctrName]
    }
  }
  :if ([:len $ctrIds] = 0) do={
    /container add file=$tarFile name=$ctrName interface=$vethName mountlists=$mountList envlists=$envList \
      root-dir=$rootDir dns=$dnsServer start-on-boot=yes restart-policy=on-failure logging=yes comment=$ctrComment
    :set ctrIds [/container find where name=$ctrName]
    :put ("[HSP2] Container added: " . $ctrName)
  } else={
    :put ("[HSP2] Container already on target image: " . $tarFile)
  }

  # ----------------------------------------------------------------------------
  # 8. Wait for extraction, start container, print local pairing URIs
  # ----------------------------------------------------------------------------
  :if ([:len $ctrIds] > 0) do={
    :local cid ($ctrIds->0)
    :local started false
    :put "[HSP2] Waiting for extraction & starting container (up to 60s)..."
    :for i from=1 to=30 do={
      :if (!$started) do={
        :if ([:len [/container find where name=$ctrName running=yes]] > 0) do={
          :set started true
        } else={
          :if ([:len [/container find where name=$ctrName stopped=yes]] > 0) do={
            :do { /container start $cid } on-error={}
          }
          :delay 2s
          :if ([:len [/container find where name=$ctrName running=yes]] > 0) do={
            :set started true
          }
        }
      }
    }

    /container print detail where name=$ctrName
    :if ($started) do={
      :put "[HSP2] SUCCESS: hsp2-stealth container is RUNNING!"
      :delay 2s
      :put "================================================================"
      :put "[HSP2] Your locally generated pairing URIs (copy to phone App):"
      :put "================================================================"
      :do {
        :if ([:len [/file find where name=$urisFile]] > 0) do={
          :put [/file get $urisFile contents]
        } else={
          :put [/file get ("/" . $urisFile) contents]
        }
      } on-error={
        :put ("[HSP2][INFO] Print manually in 3s: :put [/file get \"" . $urisFile . "\" contents]")
      }
      :put "================================================================"
    } else={
      :put "[HSP2][WARN] Not yet running. Check extraction/logs:"
      :put ("  /container print detail where name=\"" . $ctrName . "\"")
      :put "  /log print where topics~\"container\""
      :put ("  /container start [find where name=\"" . $ctrName . "\"]")
    }
  } else={
    :put "[HSP2][ERROR] Container was not created. Check /log print where topics~\"container\""
  }

  :put "[HSP2] Setup finished. (Existing veth-hsp2 @ 172.17.0.4 was NOT modified.)"
}

# ==============================================================================
# Optional helpers (copy & run manually if needed)
# ==============================================================================

# [A] Allow VPN clients to access RB5009 WinBox/WebFig (exposes input services to bridge-hsp):
# /interface list member add list=LAN interface=bridge-hsp

# [B] View your locally generated pairing URIs again:
# :put [/file get "usb1/hsp2/config/pairing-uris.txt" contents]

# [C] Clean uninstall (keeps usb1/hsp2/config/server.toml & pairing-uris.txt safe):
# /container stop [find where name="hsp2-stealth"]
# :delay 3s
# /container remove [find where name="hsp2-stealth"]
# /container mounts remove [find where list="MOUNT_HSPV2"]
# /container envs remove [find where list="ENV_HSPV2"]
# /ip firewall nat remove [find where comment~"^HSP2:"]
# /ip firewall filter remove [find where comment~"^HSP2:"]
# /ip firewall mangle remove [find where comment~"^HSP2:"]
# /ipv6 firewall nat remove [find where comment~"^HSP2:"]
# /ipv6 firewall filter remove [find where comment~"^HSP2:"]
# /ipv6 firewall mangle remove [find where comment~"^HSP2:"]
# /interface bridge port remove [find where interface="veth-hspv2"]
# /interface veth remove [find where name="veth-hspv2"]
