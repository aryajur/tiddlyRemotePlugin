-- Script to run migrations
-- Usage: lua migrations <domain> [datetime] [CLEAN]
-- Will run all migrations up to but not including the given datetime. If datetime not given then all migrations run.
-- Use the CLEAN parameter to clean the database of all migrations up the but not including the given datetime index
-- eg. > lua migrations amved.karm	# Will run all Migrations that have not been run
-- eg. > lua migrations amved.karm 201607070000 CLEAN	# Will roll back all migrations up to but not including the given date and time

--require("submodsearcher")
pgmoon = require("pgmoon")
config = require("config")
-- config table must have:
--	* host
--	* port
--	* user
--	* password
require("errorH")	-- ERROR handler module
_ERR.DEBUG = true
--config.password = "unicorns"

local DEFAULTDATABASE = "postgres"

config.database = DEFAULTDATABASE

-- Copy table t1 to t2 overwriting any common keys
-- If full is true then copy is recursively going down into nested tables
-- returns t2 
local function copyTable(t1,t2,full)
	for k,v in pairs(t1) do
		if type(v) == "number" or type(v) == "string" or type(v) == "boolean" or type(v) == "function" or type(v) == "thread" or type(v) == "userdata" then
			if type(k) == "table" and full then
				local kp = {}
				copyTable(k,kp,true)
				t2[kp] = v
			else
				t2[k] = v
			end
		else
			-- type(v) = ="table"
			if full then 
				if type(k) == "table" then
					local kp = {}
					copyTable(k,kp,true)
					t2[kp] = {}
					copyTable(v,t2[kp],true)
				else
					t2[k] = {}
					copyTable(v,t2[k],true)
				end
			else
				t2[k] = v
			end
		end
	end
	return t2
end

-- Unprotect the pgmoon functions because any failures executing that will be errors to end the program
local pgmoonNew = pgmoon.new

pgmoon.new = function(t)
	local stat = {pgmoonNew(t)}
	if stat[1] == nil then
		error(stat[2],2)
	end
	local p = stat[1]
	p.connect = _ERR.unprotect(p.connect)
	p.query = _ERR.unprotect(p.query)
	return p
end

function connectDB(db)
	local cfg = config
	if db then
		local configL = {}
		copyTable(config,configL)
		configL.database = db
		cfg = configL
	end
	_ERR.T = "Creating instance of database connection "..cfg.database
	local pg = pgmoon.new(cfg)
	_ERR.T = "Connect to the database."
	pg:connect()
	return pg
end


local CLEAN, dateTime

if not arg[1] or (arg[2] and arg[2] ~= "CLEAN" and (arg[2]:find("[^%d]") or #arg[2] ~= 12)) or (arg[2] and arg[3] and arg[3] ~= "CLEAN") then 
	print("Usage: lua migrations <domain> [datetime] [CLEAN]\nWill run all migrations up to but not including the given datetime. If datetime not given then all migrations run.\nUse the CLEAN parameter to clean the database of all migrations up the but not including the given datetime index\neg. > lua migrations amved.karm\neg. > lua migrations amved.karm 201607070000 CLEAN")
	os.exit()
end

local path = arg[1]

dateTime = arg[2] ~= "CLEAN" and arg[2]
CLEAN = dateTime and arg[3] or arg[2]=="CLEAN"
--[[
_ERR.T = "arg1="..tostring(path)
_ERR.T = "arg2="..tostring(arg[2])
_ERR.T = "arg3="..tostring(arg[3])
_ERR.T = "datetime="..tostring(dateTime)
_ERR.T = "CLEAN="..tostring(CLEAN)
]]

local function file_exists(file)
	local f = io.open(file,"rb")
	if not f then
		return nil
	end
	f:close()
	return true
end

-- To run the migrations code in the migrations global table already loaded
function runmigrations()
	local done = "000000000000"
	local stat,msg,recon,pg,_ERR_TryWithFinal
	stat,pg = pcall(connectDB,migrations.database)
	if stat then
		_ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
		_ERR.T = "Create _MIGRATIONS table if does not exist."
		pg:query("CREATE TABLE IF NOT EXISTS _MIGRATIONS (ID INTEGER PRIMARY KEY, LAST_KEY CHAR(12))") 
		
		_ERR.T = "Get the last Migration run."
		stat,msg = pg:query("SELECT * FROM _MIGRATIONS WHERE ID = 1")
		if stat and stat[1] then
			done = stat[1].last_key
		end
	else
		-- The database does not exist yet. So run the 1st Migration and then reconnect
		recon = true
	end
	
	_ERR.T = "Start the loop to go through all migration entries to run"
	local runList = {}
	for k,v in pairs(migrations) do
		if k:match("^%d%d%d%d%d%d%d%d%d%d%d%d$") and k > done and ((dateTime and k < dateTime) or not dateTime)  then
			-- Add the migration to the run list
			runList[#runList + 1] = {k,v}
		end
	end

	_ERR.T = "Sort the migrations "..#runList
	table.sort(runList,function(one,two)
		return one[1] < two[1]
	end)
	
	_ERR.T = "Run the migrations in order."
	for i = 1,#runList do
		if i == 2 and recon then
			_ERR.T = "Connect to the database "..migrations.database
			pg = connectDB(migrations.database)
			_ERR_TryWithFinal = function()	-- Finalizer FUnction
				_ERR.T = "Run the finalizer and disconnect from the database"
				pg:disconnect()
			end
			_ERR.T = "Create _MIGRATIONS table if does not exist."
			pg:query("CREATE TABLE IF NOT EXISTS _MIGRATIONS (ID INTEGER PRIMARY KEY, LAST_KEY CHAR(12))") 
			recon = nil
		end
		stat,msg = pcall(runList[i][2].m)
		if not stat then
			-- Enter information that we are done till i-1
			if i-1>0 and not recon then
				if done == "000000000000" then
					pg:query("INSERT INTO _MIGRATIONS (ID,LAST_KEY) VALUES (1,'"..runList[i-1][1].."')")
				else
					pg:query("UPDATE _MIGRATIONS SET LAST_KEY = '"..runList[i-1][1].."' WHERE ID = 1")
				end
			end
			error("Error running migrations: "..runList[i][1]..": "..msg)
		end
	end
	
	if recon then
		_ERR.T = "Create _MIGRATIONS table if does not exist."
		pg:query("CREATE TABLE IF NOT EXISTS _MIGRATIONS (ID INTEGER PRIMARY KEY, LAST_KEY CHAR(12))") 
		recon = nil
	end
	_ERR.T = "All migrations ran successfully. Now update the migrationst able with last migration number "..(pg and #runList>0 and runList[#runList][1] or "nil")
	-- Enter the information that this is done
	if done == "000000000000" and pg and #runList > 0 then
		pg:query("INSERT INTO _MIGRATIONS (ID,LAST_KEY) VALUES (1,'"..runList[#runList][1].."')")
	elseif pg and #runList > 0 then
		pg:query("UPDATE _MIGRATIONS SET LAST_KEY = '"..runList[#runList][1].."' WHERE ID = 1")
	end
	return true
end

-- To run the rollback code from the migrations global table already loaded
function runrollback()
	local pg = connectDB(migrations.database)
	local _ERR_TryWithFinal = function()	-- Finalizer FUnction
		_ERR.T = "Run the finalizer and disconnect from the database"
		pg:disconnect()
	end
	_ERR.T = "Create _MIGRATIONS table if does not exist."
	pg:query("CREATE TABLE IF NOT EXISTS _MIGRATIONS (ID INTEGER PRIMARY KEY, LAST_KEY CHAR(12))") 
	
	_ERR.T = "Get the last Migration run."
	local stat,msg = pg:query("SELECT * FROM _MIGRATIONS WHERE ID = 1")
	local done = "000000000000"
	if stat and stat[1] then
		done = stat[1].last_key
	end

	-- Start the loop to go through all rollback entries to run
	_ERR.T = "Assemble the migrations list."
	local runList = {}
	local final	-- To get the migration number up till where the migrations will be done after the rollback task is done
	for k,v in pairs(migrations) do
		if k:match("^%d%d%d%d%d%d%d%d%d%d%d%d$") and k<=done and ((dateTime and k > dateTime) or not dateTime) then
			-- Add the migration to the run list
			runList[#runList + 1] = {k,v}
		elseif k:match("^%d%d%d%d%d%d%d%d%d%d%d%d$") then
			if final then
				if k > final then
					final = k
				end
			else
				final = k
			end
		end
	end
	
	if #runList == 0 then
		return true
	end

	_ERR.T = "Sort the migrations from latest date to earliest"
	table.sort(runList,function(one,two)
		return one[1] > two[1]
	end)

	if runList[#runList][1] == final then
		final = nil
	end
	
	_ERR.T = "Start the loop to go through all migration entries to run"
	for i = 1,#runList do
		stat,msg = pcall(runList[i][2].c)
		if not stat then
			-- Enter information that migrations are done till i+1
			if i+1<=#runList then
				if done == "000000000000" then
					pg:query("INSERT INTO _MIGRATIONS (ID,LAST_KEY) VALUES (1,'"..runList[i+1][1].."')")
				else
					pg:query("UPDATE _MIGRATIONS SET LAST_KEY = '"..runList[i+1][1].."' WHERE ID = 1")
				end
			elseif final then
				if done == "000000000000" then
					pg:query("INSERT INTO _MIGRATIONS (ID,LAST_KEY) VALUES (1,'"..final.."')")
				else
					pg:query("UPDATE _MIGRATIONS SET LAST_KEY = '"..final.."' WHERE ID = 1")
				end			
			end
			error("Error running rollback: "..runList[i][1]..": "..msg)
		end		
	end
	-- Enter the information that this is done
	if done == "000000000000" and final then
		pg:query("INSERT INTO _MIGRATIONS (ID,LAST_KEY) VALUES (1,'"..final.."')")
	elseif final then
		pg:query("UPDATE _MIGRATIONS SET LAST_KEY = '"..final.."' WHERE ID = 1")
	end
	return true	
end

local function main()
	_ERR.T = "Get the migrations table for the domain"
	if not file_exists(path:gsub("%.","/").."/".."migrationList.lua") then
		return nil,"Cannot find the migrations file: "..path:gsub("%.","/").."/".."migrationList.lua"
	end
	require(path..".migrationList")
	if not migrations or type(migrations) ~= "table" then
		return nil,"No migrations to run."
	end
	if not migrations.database then
		return nil, "Could not find database name in the Migrations table."
	end
	-- Now run the migrations/clean up
	if not CLEAN then
		-- Run the migrations
		if dateTime then
			print("Run the migrations upto but not including: "..dateTime)
		else
			print("Run all migrations.")
		end
		return _ERR.protect(runmigrations)()
	else
		-- Run the cleanup
		if dateTime then
			print("Run the roll backs up till but not including: "..dateTime)
		else
			print("Run all rollbacks.")
		end
		return _ERR.protect(runrollback)()
	end
	return true
end

local stat,msg = main()
if not stat then
	print("Error: "..msg)
	os.exit()
end
print("All Done!")
