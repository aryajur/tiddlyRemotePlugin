-- TiddlyWiki remote storage server - Request entry point
-- House root.lua (MuhoortLLM, = root_for_reference.lua) with these changes:
--   1. domain path "tiddly/remote/" (subdomain "wiki"; only used for logging)
--   2. the controller file is looked up from the server folder (ngx.config.prefix()),
--      so the server works no matter which folder nginx was started from
--   3. CORS headers on every reply + browser pre-flight (OPTIONS) answered with 204
--      (the wiki runs from file:// or another origin)
--   4. JSON errors through response.lua (one envelope implementation)
-- Node counterpart: access-server/root.js

local env = require("env_helper")
local log = require("log_helper")
local response = require("response")
local settings = require("settings")

local controllersLoc = "controllers/"

local domain = {
    name = (function()
        local subdomain = env.get("SUBDOMAIN") or "wiki"
        local baseDomain = env.get("DOMAIN") or "localhost"
        return subdomain .. "." .. baseDomain
    end)(),
    path = "tiddly/remote/",
}

local function file_exists(file)
    local f = io.open(file, "rb")
    if not f then return nil end
    local ok, err, code = f:read(1)
    f:close()
    return code ~= 21
end

local uri = ngx.var.uri
local host = ngx.var.host
local method = ngx.req.get_method()

-- CORS: the plugin runs from file:// or another origin, so browsers need these headers
ngx.header["Access-Control-Allow-Origin"] = settings.get("CORS_ORIGIN")
ngx.header["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE, OPTIONS"
ngx.header["Access-Control-Allow-Headers"] = "Content-Type, X-API-Key, Authorization"

-- Browser pre-flight before PUT/DELETE or custom headers: answer it, nothing else to do
if method == "OPTIONS" then
    return ngx.exit(ngx.HTTP_NO_CONTENT)
end

ngx.log(ngx.INFO, log.build_context(), "REQUEST ", host, " ", method, " URI: ", uri)

-- This is a single-domain API server — route everything to the controller
local controllerPath = controllersLoc .. domain.path
if file_exists(ngx.config.prefix() .. controllerPath .. "controller.lua") then
    local stat, controller = pcall(require, (controllerPath .. "controller"):gsub("/", "."))
    if not stat then
        ngx.log(ngx.ERR, log.build_context(), "ERROR LOADING CONTROLLER: ", tostring(controller))
        response.error(ngx.HTTP_INTERNAL_SERVER_ERROR, "Failed to load controller")
        return
    end

    if controller and type(controller) == "table" then
        for i = 1, #controller do
            if uri:match(controller[i].uri) then
                ngx.log(ngx.NOTICE, log.build_context(), "Handler: ", controller[i].uri)
                local stat, msg = pcall(controller[i].handler, controllerPath)
                if not stat then
                    ngx.log(ngx.ERR, log.build_context(), "Handler error: ", tostring(msg))
                    if not ngx.headers_sent then
                        response.error(ngx.HTTP_INTERNAL_SERVER_ERROR, "Internal server error")
                    end
                end
                return
            end
        end
    end
end

-- No handler matched
response.error(ngx.HTTP_NOT_FOUND, "Endpoint not found")
