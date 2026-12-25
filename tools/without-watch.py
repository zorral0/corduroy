"""Trims a copy of the Xcode project down to what a free Apple account will sign from the command line:
no Watch app (unless --keep-watch comes after the path), and no app group. Without the group, Home Screen widgets can't see the logbook. The rest is unchanged."""
import re, sys
path = sys.argv[1]
text = open(path).read()
for part in () if "--keep-watch" in sys.argv else ("A006", "E005", "F302", "F003"):   # its embedding, that step, the dependency, and the target itself
    name = "C1" + "0" * 18 + part
    text = re.sub(r"^\t+" + name + r"( /\*.*?\*/)?,\n", "", text, flags=re.M)
text = re.sub(r"CODE_SIGN_ENTITLEMENTS = Corduroy\.entitlements;", "CODE_SIGN_ENTITLEMENTS = Small.entitlements;", text)
text = re.sub(r"^\t*CODE_SIGN_ENTITLEMENTS = Widgets\.entitlements;\n", "", text, flags=re.M)
text = text.replace("CODE_SIGN_ENTITLEMENTS = Widgets.entitlements; ", "")
open(path, "w").write(text)
