"""ini_set.py FILE SECTION KEY VALUE - set one key in an INI file, keeping the rest."""
import os, sys

path, section, key, value = sys.argv[1:5]
lines = open(path).read().splitlines() if os.path.exists(path) else []
out, in_sec, done, sec_seen = [], False, False, False
for line in lines:
    s = line.strip()
    if s.startswith("[") and s.endswith("]"):
        if in_sec and not done:          # leaving our section without the key
            out.append("%s=%s" % (key, value)); done = True
        in_sec = (s[1:-1] == section)
        sec_seen = sec_seen or in_sec
    elif in_sec and not done and s.split("=", 1)[0].strip() == key and "=" in s:
        line, done = "%s=%s" % (key, value), True
    out.append(line)
if in_sec and not done:
    out.append("%s=%s" % (key, value)); done = True
if not sec_seen:
    out += ["", "[%s]" % section, "%s=%s" % (key, value)]
open(path, "w").write("\n".join(out) + "\n")
