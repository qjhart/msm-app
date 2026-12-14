CREATE EXTENSION age;
LOAD 'age';
alter database :DBNAME set search_path to public, museum, ag_catalog;
