-- migrate:up
CREATE INDEX products_popularity_name_idx ON kitchen.products (popularity DESC, name);

-- migrate:down
DROP INDEX IF EXISTS kitchen.products_popularity_name_idx;
