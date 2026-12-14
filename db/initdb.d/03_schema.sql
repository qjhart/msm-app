-- =====================================================================
-- MSM collection database: data schema
-- Postgres 16+.  Source: Adlib-style XML export (see sample.xml).
--
-- Conventions
--   * Identifier columns are tablename_id.
--   * Where the XML carries an lref, that lref IS the primary key
--     (plain integer, no sequence: ids always come from the source).
--   * Child rows that have no lref in the XML use serial keys and are
--     replaced wholesale whenever their parent object is upserted.
--   * Only objects with publish_on_web = 'x' are ever loaded, so there
--     is no publish flag column.  An object that becomes unpublished is
--     deleted by the importer (cascades to all child rows).
--   * Language variants are ignored: only <value lang="neutral"> is used.
--   * Not imported (internal / out of scope): edit_history, Acquisition_items,
--     Valuations, Actions, notes (legacy memo), locations, Loans,
--     Instructions, Assessments_treatments, Rights, Record_progress,
--     structured Linear_dimensions, record_summary.
-- =====================================================================
 
create extension if not exists pg_trgm;
create extension if not exists unaccent;
 
create schema if not exists museum;
set search_path = museum, public;
 
-- ---------------------------------------------------------------------
-- Lookup tables
-- ---------------------------------------------------------------------
 
-- Production/creator.role.lref  (416 maker, 522 printer, 420 publisher)
create table creator_role (
  creator_role_id integer primary key,
  creator_role    text not null
               );
 
-- One shared thesaurus.  The same lref is used for material, technique,
-- support, subject, object_category and object_name terms
-- (e.g. 1000059 "Drawing" is both a technique and an object name).
-- Source: terms.xml  priref = term_id, <term> = term.
-- A term can carry several types (term.type repeats), e.g. "Drawing" is
-- OBJCAT + TECHN, "Ceramic" is OBJCAT + MATER.  The object join tables
-- already say which role a term plays on an object, so types are
-- descriptive; they are not used to filter facets.
-- No broader/narrower field exists in the sample, so there is no hierarchy.
create table term (
  term_id integer primary key,
  term    text not null                     -- term
);
 
-- Codes seen in term.type (neutral): OBJCAT, MATER, OBJECT, SUBJECT, TECHN,
-- NATIONALITY.  The importer adds any new code it meets.
create table term_type (
  term_type_id serial primary key,
  term_type    text not null unique,        -- neutral code
  label        text                         -- English label, e.g. 'object category'
);
 
create table term_term_type (
  term_term_type_id serial primary key,
  term_id           integer not null references term on delete cascade,
  term_type_id      integer not null references term_type,
  unique (term_id, term_type_id)
);
create index term_term_type_type_idx on term_term_type (term_type_id);
 
-- Description/description.type.lref  (183 physical description,
-- 526 Public curatorial remarks)
create table description_type (
  description_type_id integer primary key,
  description_type    text not null
);
 
-- Free_texts/free_text.type.lref  (666 Exhibition History,
-- 527 UC Davis affiliation, 518 Curator flag)
-- is_public controls whether rows of this type are loaded/indexed/exposed.
create table free_text_type (
  free_text_type_id integer primary key,
  free_text_type    text    not null,
  is_public         boolean not null default false
);
 
-- Alternative_number/alternative_number.type.lref  (516 UCOP number,
-- 525 Previous UC number)
create table alternative_number_type (
  alternative_number_type_id integer primary key,
  alternative_number_type    text not null
);
 
-- ---------------------------------------------------------------------
-- Entities that have their own lref
-- ---------------------------------------------------------------------
 
-- Production/creator.lref
create table creator (
  creator_id integer primary key,
  name       text not null,                 -- creator
  birth_year integer,                       -- creator.date_start
  death_year integer,                       -- creator.date_end
  history    text                           -- creator.history (biography)
);
 
-- Collection/collection.name.lref
create table collection (
  collection_id integer primary key,
  name          text not null               -- collection.name
);
 
-- Exhibitions/exhibition.lref
create table exhibition (
  exhibition_id    integer primary key,
  name             text not null,           -- exhibition
  reference_number text,                    -- exhibition.reference_number
  date_start       date,                    -- exhibition.date.start
  date_end         date                     -- exhibition.date.end
);
 
-- Media/media.reference.lref
create table media (
  media_id  integer primary key,
  file_name text not null                   -- media.reference
);
 
-- ---------------------------------------------------------------------
-- Object
-- ---------------------------------------------------------------------
 
-- record/@priref  (= priref element)
create table object (
  object_id        integer primary key,
  object_number    text not null unique,    -- object_number
  guid             uuid unique,             -- guid
  record_type      text,                    -- record_type (neutral), e.g. ITEM
  legal_status     text,                    -- legal_status (neutral)
  activity_status  text,                    -- activity_status (neutral)
  collection_id    integer references collection,   -- Collection/collection.name.lref
  date_start       integer,                 -- Dating/dating.date.start (year; BCE negative)
  date_end         integer,                 -- Dating/dating.date.end
  date_text        text,                    -- production_date_text
  medium           text,                    -- medium
  dimensions       text,                    -- dimension.free (display text)
  edition          text,                    -- edition
  credit_line      text,                    -- credit_line.external, else credit_line
  provenance       text,                    -- provenance_summary
  modified_at      timestamptz,             -- record/@modification
  -- Closed year range, used for the "overlaps" date filter.
  date_range       int4range generated always as (
    case when coalesce(date_start, date_end) is null then null
         else int4range(
                least(coalesce(date_start, date_end), coalesce(date_end, date_start)),
                greatest(coalesce(date_start, date_end), coalesce(date_end, date_start)),
                '[]')
    end) stored
);
create index object_collection_idx on object (collection_id);
create index object_date_range_idx on object using gist (date_range);
 
-- ---------------------------------------------------------------------
-- Repeating groups without an lref (replaced wholesale per object)
-- ---------------------------------------------------------------------
 
create table title (
  title_id   serial primary key,
  object_id  integer not null references object on delete cascade,
  sort_order integer not null default 1,
  title      text not null                  -- Titles/title
);
create index title_object_idx on title (object_id);
 
create table description (
  description_id      serial primary key,
  object_id           integer not null references object on delete cascade,
  description_type_id integer references description_type,   -- description.type.lref
  sort_order          integer not null default 1,
  description         text not null         -- Description/description
);
create index description_object_idx on description (object_id);
 
create table inscription (
  inscription_id serial primary key,
  object_id      integer not null references object on delete cascade,
  sort_order     integer not null default 1,
  inscription    text not null              -- Inscription/inscription.content
);
create index inscription_object_idx on inscription (object_id);
 
create table alternative_number (
  alternative_number_id      serial primary key,
  object_id                  integer not null references object on delete cascade,
  alternative_number_type_id integer references alternative_number_type, -- alternative_number.type.lref
  sort_order                 integer not null default 1,
  alternative_number         text not null  -- Alternative_number/alternative_number
);
create index alternative_number_object_idx on alternative_number (object_id);
 
create table free_text (
  free_text_id      serial primary key,
  object_id         integer not null references object on delete cascade,
  free_text_type_id integer references free_text_type,       -- free_text.type.lref
  sort_order        integer not null default 1,
  free_text         text not null           -- Free_texts/free_text.content
);
create index free_text_object_idx on free_text (object_id);
 
-- Label/label.text (public exhibition label text)
create table label (
  label_id   serial primary key,
  object_id  integer not null references object on delete cascade,
  sort_order integer not null default 1,
  label      text not null                  -- Label/label.text
);
create index label_object_idx on label (object_id);
 
-- ---------------------------------------------------------------------
-- Object <-> entity join tables
-- ---------------------------------------------------------------------
 
create table object_creator (
  object_creator_id serial primary key,
  object_id         integer not null references object on delete cascade,
  creator_id        integer not null references creator,
  creator_role_id   integer not null references creator_role,
  sort_order        integer not null default 1,
  unique (object_id, creator_id, creator_role_id)
);
create index object_creator_creator_idx on object_creator (creator_id, creator_role_id);
 
create table object_media (
  object_media_id serial primary key,
  object_id       integer not null references object on delete cascade,
  media_id        integer not null references media,
  sort_order      integer not null default 1,
  unique (object_id, media_id)
);
create index object_media_media_idx on object_media (media_id);
 
-- Exhibitions/exhibition.item_link.lref is the id of this link itself.
create table object_exhibition (
  object_exhibition_id integer primary key,
  object_id            integer not null references object on delete cascade,
  exhibition_id        integer not null references exhibition,
  status               text,                -- exhibition.object_status (neutral)
  unique (object_id, exhibition_id)
);
create index object_exhibition_exhibition_idx on object_exhibition (exhibition_id);
 
-- Term joins: one table per role, all pointing at the shared thesaurus.
create table object_material (
  object_material_id serial primary key,
  object_id          integer not null references object on delete cascade,
  term_id            integer not null references term,       -- Material/material.lref
  part               integer,                                -- material.part
  unique (object_id, term_id)
);
create index object_material_term_idx on object_material (term_id);
 
create table object_technique (
  object_technique_id serial primary key,
  object_id           integer not null references object on delete cascade,
  term_id             integer not null references term,      -- Technique/technique.lref
  part                integer,                               -- technique.part
  unique (object_id, term_id)
);
create index object_technique_term_idx on object_technique (term_id);
 
create table object_support (
  object_support_id serial primary key,
  object_id         integer not null references object on delete cascade,
  term_id           integer not null references term,        -- Supports/support.lref
  part              integer,                                 -- support.part
  unique (object_id, term_id)
);
create index object_support_term_idx on object_support (term_id);
 
create table object_category (
  object_category_id serial primary key,
  object_id          integer not null references object on delete cascade,
  term_id            integer not null references term,       -- Object_category/object_category.lref
  unique (object_id, term_id)
);
create index object_category_term_idx on object_category (term_id);
 
create table object_subject (
  object_subject_id serial primary key,
  object_id         integer not null references object on delete cascade,
  term_id           integer not null references term,        -- Content_subject/content.subject.lref
  subject_type      text,                                    -- content.subject.type (neutral): SUBJECT | GENRE
  sort_order        integer not null default 1,
  unique (object_id, term_id)
);
create index object_subject_term_idx on object_subject (term_id);
 
create table object_name (
  object_name_id serial primary key,
  object_id      integer not null references object on delete cascade,
  term_id        integer not null references term,           -- Object_names/object_name.lref
  unique (object_id, term_id)
);
create index object_name_term_idx on object_name (term_id);
 
-- ---------------------------------------------------------------------
-- Facet view: every facetable term in one shape.
-- (creator facet is separate: object_creator where role = maker)
-- ---------------------------------------------------------------------
create view object_facet_term as
  select object_id, term_id, 'material'::text  as facet from object_material
  union all
  select object_id, term_id, 'technique'        from object_technique
  union all
  select object_id, term_id, 'support'          from object_support
  union all
  select object_id, term_id, 'category'         from object_category
  union all
  select object_id, term_id, 'subject'          from object_subject;
 
-- ---------------------------------------------------------------------
-- Search index: one row per object, rebuilt by upsert_object().
-- Weights: A title + creator names; B subject, category, medium,
-- material, technique, support; C descriptions, labels, inscriptions;
-- D free text, alternative numbers.
-- title_text / creator_text hold plain text for trigram (typo) matching.
-- ---------------------------------------------------------------------
create table object_search (
  object_id    integer primary key references object on delete cascade,
  tsv          tsvector not null,
  title_text   text not null default '',
  creator_text text not null default ''
);
create index object_search_tsv_idx     on object_search using gin (tsv);
create index object_search_title_trgm  on object_search using gin (title_text gin_trgm_ops);
create index object_search_creator_trgm on object_search using gin (creator_text gin_trgm_ops);
 
-- Seed the small lookups seen in the sample (the importer also upserts these).
insert into term_type (term_type, label) values
  ('OBJCAT','object category'),('MATER','material'),('OBJECT','object name'),
  ('SUBJECT','subject'),('TECHN','technique'),('NATIONALITY','nationality');
insert into creator_role values (0,'unspecified'),(416,'maker'),(522,'printer'),(420,'publisher');
-- id 0 is used by the importer when a Production group has a creator but no role.
insert into description_type values (183,'physical description'),(526,'Public curatorial remarks');
insert into free_text_type values (666,'Exhibition History',true),(527,'UC Davis affiliation',true),(518,'Curator flag',false);
insert into alternative_number_type values (516,'UCOP number'),(525,'Previous UC number');
 
