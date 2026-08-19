CREATE UNIQUE INDEX IF NOT EXISTS events_event_id_key ON events(event_id);
ALTER TABLE events ADD CONSTRAINT events_event_id_unique UNIQUE USING INDEX events_event_id_key;
