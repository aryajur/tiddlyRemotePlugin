-- Migrations list file for the TiddlyWiki remote storage server.
-- Path for this file is models/postgresql/tiddly/remote
-- Run with:  models/postgresql/migrate.sh  (= migrations.lua tiddly.remote, see the README)
--
-- Same format as the house migration lists: each entry is keyed YYYYMMDDHHMM, has
-- m (migrate) and c (cleanup = undo); migrations.lua runs them in order and records
-- the last one done in the _MIGRATIONS table.
--
-- Data model (replaces the Node server's JSON files):
--   groups, users, user_groups      users.json / groups.json
--   tiddlers, tiddler_groups        tiddlers/*.json  (groups + owner were inside each file)
--   group_requests                  requests.json
--   sessions                        the Node server's in-memory login tokens
--   audit_log                       the "ADMIN <who>: <what>" log lines, kept in the database
-- Lists are kept in order with a "position" column (the Node server kept array order).
-- No ARRAY columns (pgmoon would need lpeg to read them): tags/fields are jsonb.

local pgmoon = pgmoon
local connectDB = connectDB
local _ERR = _ERR		-- errorH module is included

-- Table to store all the migrations and their cleanup actions
migrations = {
	database = os.getenv("DB_NAME") or "tiddlywiki"
}

-- The migrations listing goes below

-- Migrations index is YYYYMMDDHHMM
migrations["202611241000"] = {
	m = function()
		local pg = connectDB()
		_ERR.T = "Create the "..migrations.database.." database"
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			local list = pg:query("SELECT datname FROM pg_database;")
			for i = 1,#list do
				if list[i].datname == migrations.database then
					error("Database already exists.")
				end
			end
			-- Owned by the connecting user (DB_USER, needs the CREATEDB right)
			pg:query("CREATE DATABASE "..pg:escape_identifier(migrations.database).." ENCODING 'UTF8' TEMPLATE template0;")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end,
	c = function()
		local pg = connectDB()
		_ERR.T = "Terminate all connections to the database."
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query("select pg_terminate_backend(pid) from pg_stat_activity where datname="..pg:escape_literal(migrations.database).." and pid <> pg_backend_pid();")
			_ERR.T = "Delete the "..migrations.database.." database."
			pg:query("DROP DATABASE IF EXISTS "..pg:escape_identifier(migrations.database)..";")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end
}

migrations["202611241010"] = {
	m = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Create the tables for groups, users and group memberships."
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query([[
CREATE TABLE groups (
	name        text PRIMARY KEY CHECK (name = lower(name)),
	description text NOT NULL DEFAULT '',
	visibility  text NOT NULL DEFAULT 'private' CHECK (visibility IN ('public', 'private', 'admin')),
	created     timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE users (
	username      text PRIMARY KEY CHECK (username = lower(username)),
	password_hash text NOT NULL,
	is_admin      boolean NOT NULL DEFAULT false,
	disabled      boolean NOT NULL DEFAULT false,
	default_group text REFERENCES groups(name) ON DELETE SET NULL ON UPDATE CASCADE,
	created       timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE user_groups (
	username   text NOT NULL REFERENCES users(username) ON DELETE CASCADE ON UPDATE CASCADE,
	group_name text NOT NULL REFERENCES groups(name) ON DELETE CASCADE ON UPDATE CASCADE,
	position   integer NOT NULL DEFAULT 0,
	PRIMARY KEY (username, group_name)
);
CREATE INDEX user_groups_group ON user_groups (group_name);
]])
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end,
	c = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Delete the tables user_groups, users, groups"
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query("DROP TABLE IF EXISTS user_groups; DROP TABLE IF EXISTS users; DROP TABLE IF EXISTS groups;")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end
}

migrations["202611241020"] = {
	m = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Create the tables for tiddlers and their groups."
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			-- created/modified/modifier are kept exactly as TiddlyWiki sends them (text).
			-- extra = any other properties of the saved tiddler, returned unchanged.
			-- owner is a plain username, NOT a reference: it stays when the user is
			-- deleted (the admin panel shows "deleted user"), as on the Node server.
			pg:query([[
CREATE TABLE tiddlers (
	title      text PRIMARY KEY,
	text       text NOT NULL DEFAULT '',
	tags       jsonb NOT NULL DEFAULT '[]',
	fields     jsonb NOT NULL DEFAULT '{}',
	created    text,
	modified   text,
	modifier   text,
	extra      jsonb NOT NULL DEFAULT '{}',
	owner      text,
	revision   integer NOT NULL DEFAULT 1,
	updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX tiddlers_owner ON tiddlers (owner);
CREATE TABLE tiddler_groups (
	title      text NOT NULL REFERENCES tiddlers(title) ON DELETE CASCADE ON UPDATE CASCADE,
	group_name text NOT NULL REFERENCES groups(name) ON DELETE CASCADE ON UPDATE CASCADE,
	position   integer NOT NULL DEFAULT 0,
	PRIMARY KEY (title, group_name)
);
CREATE INDEX tiddler_groups_group ON tiddler_groups (group_name);
]])
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end,
	c = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Delete the tables tiddler_groups, tiddlers"
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query("DROP TABLE IF EXISTS tiddler_groups; DROP TABLE IF EXISTS tiddlers;")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end
}

migrations["202611241030"] = {
	m = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Create the table for requests to join a group."
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query([[
CREATE TABLE group_requests (
	id         text PRIMARY KEY,
	username   text NOT NULL REFERENCES users(username) ON DELETE CASCADE ON UPDATE CASCADE,
	group_name text NOT NULL REFERENCES groups(name) ON DELETE CASCADE ON UPDATE CASCADE,
	message    text NOT NULL DEFAULT '',
	status     text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
	created    timestamptz NOT NULL DEFAULT now(),
	decided    timestamptz,
	decided_by text,
	reason     text
);
CREATE INDEX group_requests_status ON group_requests (status);
CREATE UNIQUE INDEX group_requests_one_pending ON group_requests (username, group_name) WHERE status = 'pending';
]])
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end,
	c = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Delete Table group_requests"
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query("DROP TABLE IF EXISTS group_requests;")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end
}

migrations["202611241040"] = {
	m = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Create the tables for login sessions and the audit log."
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			-- Only a SHA-256 of each login token is stored, never the token itself
			pg:query([[
CREATE TABLE sessions (
	token_hash text PRIMARY KEY,
	username   text NOT NULL REFERENCES users(username) ON DELETE CASCADE ON UPDATE CASCADE,
	created    timestamptz NOT NULL DEFAULT now(),
	expires_at timestamptz NOT NULL
);
CREATE INDEX sessions_user ON sessions (username);
CREATE INDEX sessions_expires ON sessions (expires_at);
CREATE TABLE audit_log (
	id     bigserial PRIMARY KEY,
	at     timestamptz NOT NULL DEFAULT now(),
	actor  text,
	action text NOT NULL
);
]])
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end,
	c = function()
		local pg = connectDB(migrations.database)
		_ERR.T = "Delete the tables audit_log, sessions"
		local _ERR_TryWithFinal = function()	-- Finalizer FUnction
			_ERR.T = "Run the finalizer and disconnect from the database"
			pg:disconnect()
		end
			pg:query("DROP TABLE IF EXISTS audit_log; DROP TABLE IF EXISTS sessions;")
		_ERR.EndTryWithFinal()
		_ERR.T = "Disconnect from the database"
		pg:disconnect()
		return true
	end
}
