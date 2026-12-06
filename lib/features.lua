-- features: which optional parts this copy of a program has. The source
-- layout has everything; build.py replaces this module in builds that leave
-- parts out (see TARGETS in build.py), e.g. syncserver-lite without keys.
-- Code that uses an optional part checks its flag first.
return {
  keys = true, -- upload keys: admin key, user keys per folder (lib/auth.lua, lib/hash.lua)
}
