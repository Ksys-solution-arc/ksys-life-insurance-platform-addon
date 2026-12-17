#!/usr/bin/env python3
"""Run the unit tests of the KSYS custom Kong plugins in LuaJIT (the same Lua engine as Kong).

    pip install --user lupa          # once: Python bindings that include LuaJIT
    python3 scripts/test-kong-plugins.py

Exit code 0 = all tests passed. The tests are in scripts/test-kong-plugins.lua.
"""
import pathlib
import re
import sys

try:
    from lupa import luajit21 as lupa
except ImportError:
    try:
        import lupa  # older lupa: the default runtime is LuaJIT when it is installed
    except ImportError:
        sys.exit("lupa is not installed: pip install --user lupa")

ROOT = pathlib.Path(__file__).resolve().parent.parent
GATEWAY = ROOT / "konnect" / "modules" / "gateway"


def cert_check_lua():
    """The partner certificate check from partners.tf, with one test partner filled in."""
    tf = (GATEWAY / "partners.tf").read_text()
    m = re.search(r"partner_cert_check_lua = <<-LUA\n(.*?)\n\s*LUA\n", tf, re.S)
    if not m:
        return None
    code = m.group(1).replace(
        "${local.partner_cert_lua}",
        '  ["4a72705a196211d314337fd3c7683ff19f21ab07d630cbc3b5a9e4b7d174d210"] = "acme-insurance",',
    )
    if "${" in code:
        sys.exit("unexpected Terraform interpolation left in the certificate check Lua")
    return code


def main():
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    if "LuaJIT" not in str(lua.eval("jit and jit.version or ''")):
        sys.exit("lupa must run LuaJIT (Kong's engine)")
    g = lua.globals()
    g.PLUGINS_DIR = str(GATEWAY / "plugins")
    g.READ_FILE = lambda path: pathlib.Path(path).read_text()
    g.CERT_CHECK_LUA = cert_check_lua()
    failed = lua.execute((ROOT / "scripts" / "test-kong-plugins.lua").read_text())
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
