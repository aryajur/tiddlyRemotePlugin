-- Minimal globals for the TiddlyWiki remote storage server.
-- log_helper.lua is the house file (MuhoortService / MuhoortLLM) and reads _VERSION
-- from this module for its log-line prefix ("[v=... rid=... ip=...]").
--
-- Bump this whenever the deployed server changes enough that log archaeology wants
-- a clear version boundary.

return {
    _VERSION = "00.2026.12.03.2",
}
