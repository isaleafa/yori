package main

import (
	"database/sql"
	"strings"

	_ "modernc.org/sqlite"
)

func openDB(path string) (*sql.DB, error) {
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	for _, pragma := range []string{
		`PRAGMA journal_mode=WAL`,
		`PRAGMA synchronous=NORMAL`,
		`PRAGMA busy_timeout=5000`,
	} {
		if _, err = db.Exec(pragma); err != nil {
			db.Close()
			return nil, err
		}
	}
	if err = migrateDB(db); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}

func migrateDB(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec(`CREATE TABLE IF NOT EXISTS messages(
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		fingerprint BLOB UNIQUE NOT NULL,
		sender TEXT,
		body TEXT,
		received_at INTEGER,
		status TEXT,
		is_read INTEGER NOT NULL DEFAULT 0,
		is_picked_up INTEGER NOT NULL DEFAULT 0,
		push_attempts INTEGER NOT NULL DEFAULT 0,
		next_attempt_at INTEGER NOT NULL DEFAULT 0,
		lease_until INTEGER NOT NULL DEFAULT 0,
		lease_token TEXT NOT NULL DEFAULT '',
		source TEXT NOT NULL DEFAULT 'f50',
		sim_slot TEXT NOT NULL DEFAULT ''
	);
	CREATE TABLE IF NOT EXISTS sessions(token BLOB PRIMARY KEY,expires INTEGER);`); err != nil {
		return err
	}
	rows, err := tx.Query(`PRAGMA table_info(messages)`)
	if err != nil {
		return err
	}
	columns := map[string]bool{}
	for rows.Next() {
		var cid, notNull, pk int
		var name, columnType string
		var defaultValue any
		if err = rows.Scan(&cid, &name, &columnType, &notNull, &defaultValue, &pk); err != nil {
			rows.Close()
			return err
		}
		columns[name] = true
	}
	if err = rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()

	for _, column := range []struct{ name, definition string }{
		{"is_read", "INTEGER NOT NULL DEFAULT 0"},
		{"is_picked_up", "INTEGER NOT NULL DEFAULT 0"},
		{"push_attempts", "INTEGER NOT NULL DEFAULT 0"},
		{"next_attempt_at", "INTEGER NOT NULL DEFAULT 0"},
		{"lease_until", "INTEGER NOT NULL DEFAULT 0"},
		{"lease_token", "TEXT NOT NULL DEFAULT ''"},
		{"source", "TEXT NOT NULL DEFAULT 'f50'"},
		{"sim_slot", "TEXT NOT NULL DEFAULT ''"},
	} {
		if columns[column.name] {
			continue
		}
		if _, err = tx.Exec("ALTER TABLE messages ADD COLUMN " + column.name + " " + column.definition); err != nil {
			return err
		}
	}
	var createSQL string
	if err = tx.QueryRow(`SELECT sql FROM sqlite_master WHERE type='table' AND name='messages'`).Scan(&createSQL); err != nil {
		return err
	}
	if !strings.Contains(strings.ToUpper(createSQL), "AUTOINCREMENT") {
		if _, err = tx.Exec(`CREATE TABLE messages_new(
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			fingerprint BLOB UNIQUE NOT NULL,
			sender TEXT,
			body TEXT,
			received_at INTEGER,
			status TEXT,
			is_read INTEGER NOT NULL DEFAULT 0,
			is_picked_up INTEGER NOT NULL DEFAULT 0,
			push_attempts INTEGER NOT NULL DEFAULT 0,
			next_attempt_at INTEGER NOT NULL DEFAULT 0,
			lease_until INTEGER NOT NULL DEFAULT 0,
			lease_token TEXT NOT NULL DEFAULT '',
			source TEXT NOT NULL DEFAULT 'f50',
			sim_slot TEXT NOT NULL DEFAULT ''
		);
		INSERT INTO messages_new(id,fingerprint,sender,body,received_at,status,is_read,is_picked_up,push_attempts,next_attempt_at,lease_until,lease_token,source,sim_slot)
		SELECT id,fingerprint,sender,body,received_at,status,is_read,is_picked_up,push_attempts,next_attempt_at,lease_until,lease_token,source,sim_slot FROM messages;
		DROP TABLE messages;
		ALTER TABLE messages_new RENAME TO messages;`); err != nil {
			return err
		}
	}
	if _, err = tx.Exec(`CREATE INDEX IF NOT EXISTS messages_delivery_due
		ON messages(status,next_attempt_at,lease_until,id);
	CREATE TABLE IF NOT EXISTS feed_items(
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		channel TEXT NOT NULL DEFAULT 'general',
		level TEXT NOT NULL DEFAULT 'info',
		title TEXT NOT NULL,
		body_md TEXT NOT NULL,
		source TEXT NOT NULL DEFAULT '',
		dedupe_key TEXT UNIQUE,
		created_at INTEGER NOT NULL,
		is_read INTEGER NOT NULL DEFAULT 0,
		is_starred INTEGER NOT NULL DEFAULT 0
	);
	CREATE INDEX IF NOT EXISTS feed_items_channel_id ON feed_items(channel,id DESC);
	CREATE INDEX IF NOT EXISTS feed_items_read_id ON feed_items(is_read,id DESC);
	CREATE INDEX IF NOT EXISTS feed_items_starred_id ON feed_items(is_starred,id DESC);
	CREATE INDEX IF NOT EXISTS feed_items_level_id ON feed_items(level,id DESC);
	CREATE TABLE IF NOT EXISTS app_settings(
		key TEXT PRIMARY KEY,
		value TEXT NOT NULL
	);`); err != nil {
		return err
	}
	return tx.Commit()
}
