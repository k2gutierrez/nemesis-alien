#!/usr/bin/env bash
# Shows which DVN the OApp is currently using on each side, and what a message would cost.
set -uo pipefail
AC=${CURTIS_RPC:-https://apechain.calderachain.xyz/http}
RC=${RH_RPC:-https://rpc.mainnet.chain.robinhood.com}
EC=${CURTIS_ENDPOINT:-0x6f475642a6e85809b1c36fa62763669b1b48dd5b}
ER=${RH_ENDPOINT:-0x6f475642a6e85809b1c36fa62763669b1b48dd5b}
SENDLIB=${SENDLIB:-0xc39161c743d0307eb9bcc9fef03eeb9dc4802de7}
RECVLIB=${RECVLIB:-0xe1844c5d63a9543023008d332bd3d2e6f1fe1043}
EID=${RH_EID:-30416}
SRC_EID=${CURTIS_EID:-30312}

get() { for f in deployments/spore.env deployments/apechain.env deployments/robinhood.env; do
  v=$(grep -h "^NEXT_PUBLIC_$1=" "$f" 2>/dev/null | head -1 | cut -d= -f2); [ -n "$v" ] && { printf '%s' "$v"; return; }; done; }
CONTROL=$(get MISSION_CONTROL); RECV=$(get MISSION_RECEIVER)

dvns() { # $1 endpoint $2 oapp $3 lib $4 eid $5 rpc
  local raw
  raw=$(cast call "$1" 'getConfig(address,address,uint32,uint32)(bytes)' "$2" "$3" "$4" 2 --rpc-url "$5" 2>/dev/null)
  python3 - "$raw" <<'PY'
import sys
h=sys.argv[1].strip()[2:]
if len(h) < 200: print("   (none)"); raise SystemExit
w=[h[i:i+64] for i in range(0,len(h),64)]; s=w[1:]
conf=int(s[0],16); req=int(s[1],16)
off=int(s[4],16)//32; ln=int(s[off],16) if len(s)>off else 0
print(f"   confirmations={conf}  requiredDVNs={req}")
for a in s[off+1:off+1+ln]: print("   dvn 0x"+a[24:])
PY
}

echo "send side (ApeChain -> $EID)"
echo "  oapp $CONTROL"
dvns "$EC" "$CONTROL" "$SENDLIB" "$EID" "$AC"
echo "receive side (collection <- $SRC_EID)"
echo "  oapp $RECV"
dvns "$ER" "$RECV" "$RECVLIB" "$SRC_EID" "$RC"
echo
echo "message cost:"
cast call "$CONTROL" 'quote(uint8)(uint256,uint256)' 6 --rpc-url "$AC" 2>&1 | sed 's/^/  /'
