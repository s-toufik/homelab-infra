-- migrate:up
-- Store products sold in France, imported by kitchen-atelier from Open Food Facts' JSON export, and searched
-- by brand and name from the Kitchen page. 008's default privileges already open new kitchen tables to
-- kitchen_atelier.
CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE TABLE kitchen.products (
    code             text        PRIMARY KEY,
    name             text        NOT NULL CHECK (length(name) BETWEEN 1 AND 300),
    brand            text,
    -- Brand and name, lower case and without accents: what a search matches word by word.
    search_text      text        NOT NULL,
    quantity         text,
    serving_grams    numeric     CHECK (serving_grams IS NULL OR serving_grams > 0),
    kcal_per_100g    numeric     NOT NULL CHECK (kcal_per_100g >= 0),
    protein_per_100g numeric     NOT NULL CHECK (protein_per_100g >= 0),
    carb_per_100g    numeric     NOT NULL CHECK (carb_per_100g >= 0),
    fat_per_100g     numeric     NOT NULL CHECK (fat_per_100g >= 0),
    nutrition        jsonb       NOT NULL DEFAULT '{}'::jsonb,
    -- How often the product was scanned: the most bought come first.
    popularity       integer     NOT NULL DEFAULT 0,
    -- When Open Food Facts last changed it, and when an import last saw it.
    modified_at      timestamptz NOT NULL,
    imported_at      timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX products_search_text_trgm_idx ON kitchen.products USING gin (search_text gin_trgm_ops);
CREATE INDEX products_modified_at_idx ON kitchen.products (modified_at);
CREATE INDEX products_imported_at_idx ON kitchen.products (imported_at);

-- migrate:down
DROP TABLE IF EXISTS kitchen.products;
