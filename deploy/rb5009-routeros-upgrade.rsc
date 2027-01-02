# ==============================================================================
# MikroTik RB5009 (RouterOS 7.26rc4+) - HSP v2.3.8 In-Place Upgrade Script
# ==============================================================================
# Upgrades existing hsp2-stealth container (v2.0.0..v2.3.7 -> v2.3.8):
#   - Hardened bridge-only HTTP telemetry server on 0.0.0.0:9099 (resilient accept loop,
#     numeric IPv4 peer ordering, single-atomic send_epoch read, validated client IP)
#   - Preserves auto-heal dead-peer watchdog, TCP keepalive & priority Pong queue
#
# Zero-PSK-Loss guarantee:
#   - Strictly preserves usb1/hsp2/config/server.toml & pairing-uris.txt!
#   - Existing Galaxy S23 & Pixel 9 Pro pairing URIs continue working directly.
#   - Pre-flight checks veth-hspv2, MOUNT_HSPV2 & ENV_HSPV2 before touching anything.
# ==============================================================================

{
  :local diskPrefix "usb1"
  :local tarUrl     "https://raw.githubusercontent.com/xiwaya/hsp2-stealth/v2.3.8/releases/v2.3.8/hsp2-server-arm64.tar"
  :local newTar     ($diskPrefix . "/hsp2-server-arm64-v2.3.8.tar")
  :local oldTar0    ($diskPrefix . "/hsp2-server-arm64.tar")
  :local oldTar1    ($diskPrefix . "/hsp2-server-arm64-v2.2.0.tar")
  :local oldTar2    ($diskPrefix . "/hsp2-server-arm64-v2.2.1.tar")
  :local oldTar3    ($diskPrefix . "/hsp2-server-arm64-v2.3.0.tar")
  :local oldTar4    ($diskPrefix . "/hsp2-server-arm64-v2.3.1.tar")
  :local oldTar5    ($diskPrefix . "/hsp2-server-arm64-v2.3.2.tar")
  :local oldTar6    ($diskPrefix . "/hsp2-server-arm64-v2.3.3.tar")
  :local oldTar7    ($diskPrefix . "/hsp2-server-arm64-v2.3.4.tar")
  :local oldTar8    ($diskPrefix . "/hsp2-server-arm64-v2.3.5.tar")
  :local oldTar9    ($diskPrefix . "/hsp2-server-arm64-v2.3.6.tar")
  :local oldTar10   ($diskPrefix . "/hsp2-server-arm64-v2.3.7.tar")
  :local ctrName    "hsp2-stealth"
  :local ctrComment "HSP v2 Multi-Algo Core"
  :local vethName   "veth-hspv2"
  :local mountList  "MOUNT_HSPV2"
  :local envList    "ENV_HSPV2"
  :local rootDir    ($diskPrefix . "/hsp2/rootfs")
  :local dnsServer  "192.168.88.1"

  :put "[HSP2] Running pre-flight checks..."
  :if ([:len [/interface veth find where name=$vethName]] = 0) do={
    :put ("[HSP2][ERROR] Missing veth " . $vethName . ". Run rb5009-routeros-setup.rsc for initial install.")
    :error ("missing " . $vethName)
  }
  :if ([:len [/container mounts find where list=$mountList]] = 0) do={
    :put ("[HSP2][ERROR] Missing mount list " . $mountList . ". Run rb5009-routeros-setup.rsc for initial install.")
    :error ("missing " . $mountList)
  }
  :if ([:len [/container envs find where list=$envList]] = 0) do={
    :put ("[HSP2][ERROR] Missing env list " . $envList . ". Run rb5009-routeros-setup.rsc for initial install.")
    :error ("missing " . $envList)
  }

  :put "[HSP2] Downloading v2.3.8 ARMv8 image while old container remains online..."
  :local tarExists (([:len [/file find where name=$newTar]] > 0) || ([:len [/file find where name=("/" . $newTar)]] > 0))
  :if (!$tarExists) do={
    /tool fetch url=$tarUrl dst-path=$newTar check-certificate=yes http-max-redirect-count=5 idle-timeout=30s
    :delay 1s
    :set tarExists (([:len [/file find where name=$newTar]] > 0) || ([:len [/file find where name=("/" . $newTar)]] > 0))
    :if (!$tarExists) do={
      :put ("[HSP2][ERROR] Fetch failed; old container left untouched! Missing: " . $newTar)
      :error ("missing " . $newTar)
    }
    :put "[HSP2] Download v2.3.8 OK."
  } else={
    :put ("[HSP2] Using existing tar: " . $newTar)
  }

  :local existingIds [/container find where name=$ctrName]
  :if ([:len $existingIds] > 0) do={
    :put "[HSP2] Stopping old hsp2-stealth container..."
    :do { /container stop $existingIds } on-error={}
    :for i from=1 to=15 do={
      :if ([:len [/container find where name=$ctrName running=yes]] > 0) do={
        :delay 1s
      }
    }
    :delay 1s
    /container remove $existingIds
    :delay 1s
    :put "[HSP2] Old container entry removed (usb1/hsp2/config/server.toml preserved)."
  }

  :foreach oldT in=({$oldTar0; $oldTar1; $oldTar2; $oldTar3; $oldTar4; $oldTar5; $oldTar6; $oldTar7; $oldTar8; $oldTar9; $oldTar10}) do={
    :if ([:len [/file find where name=$oldT]] > 0) do={
      :do { /file remove $oldT } on-error={}
    }
    :if ([:len [/file find where name=("/" . $oldT)]] > 0) do={
      :do { /file remove ("/" . $oldT) } on-error={}
    }
  }

  /container add file=$newTar name=$ctrName interface=$vethName mountlists=$mountList envlists=$envList \
    root-dir=$rootDir dns=$dnsServer start-on-boot=yes restart-policy=on-failure logging=yes comment=$ctrComment

  :local cid ([/container find where name=$ctrName]->0)
  :local started false
  :put "[HSP2] Extracting & starting hsp2-stealth v2.3.8 (up to 60s)..."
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
    :put "[HSP2] SUCCESS: hsp2-stealth v2.3.8 is RUNNING! Existing phone PSKs preserved."
    :put "[HSP2] Bridge telemetry check: /tool/fetch url=\"http://172.17.0.20:9099/peers.json\" as-value output=user idle-timeout=3s"
  } else={
    :put "[HSP2][WARN] Container not running yet; check: /log print where topics~\"container\""
  }
}
