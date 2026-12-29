# frozen_string_literal: true

require_relative "support/authorizer_oracle"

SCHEMA_TABLES_SCHEMA = <<~SQL
	CREATE TABLE posts (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT);
	CREATE TEMP TABLE drafts (title TEXT);
SQL

# SQLite reads the schema table as sqlite_master whichever of its names the query uses, and
# temp's as sqlite_temp_master
[
	"SELECT * FROM sqlite_master",
	"SELECT name, sql FROM sqlite_schema WHERE type = 'table'",
	"SELECT name FROM main.SQLITE_SCHEMA",
	"SELECT rowid, name FROM sqlite_master",
	"SELECT name FROM aux.sqlite_master",
	"SELECT * FROM sqlite_temp_master",
	"SELECT name FROM sqlite_temp_schema",
	"SELECT name FROM temp.sqlite_master",
	"SELECT m.name FROM sqlite_master m JOIN posts p ON p.title = m.name",
	"SELECT name, seq FROM sqlite_sequence",
].each do |sql|
	test "we read what SQLite reads: #{sql}" do
		oracle = AuthorizerOracle.new(SCHEMA_TABLES_SCHEMA)
		oracle.db.execute("ATTACH ':memory:' AS aux")
		catalog = Plume::Catalog.from_sqlite(oracle.db)
		events = []
		oracle.db.authorizer = proc do |action, table, column, schema|
			events << ["#{schema}.#{table}", column.casecmp?("rowid") ? "rowid" : column] if action == AuthorizerOracle::SQLITE_READ && !column.to_s.empty?
			0
		end
		oracle.db.prepare(sql).close

		ours = Plume.reads(sql, catalog:).references.filter_map { |r| ["#{r.schema}.#{r.table}", r.column] if r.column }
		assert_equal ours.uniq.sort, events.uniq.sort
	ensure
		oracle&.close
	end
end

test "a schema table is only there for a database the catalog knows" do
	catalog = Plume::Catalog.from_sql(SCHEMA_TABLES_SCHEMA)

	assert_equal catalog.table("sqlite_schema").name, "sqlite_master"
	assert_equal catalog.table("sqlite_master", schema: "temp").name, "sqlite_temp_master"
	assert_equal catalog.table("sqlite_master", schema: "aux"), nil
	assert_equal catalog.table("sqlite_temp_master", schema: "main"), nil
	# Nor is it one of the tables of the schema
	refute catalog.tables.any? { |t| t.name.start_with?("sqlite_m", "sqlite_t") }
end

test "the first AUTOINCREMENT table of a schema brings sqlite_sequence along" do
	catalog = Plume::Catalog.from_sql(<<~SQL)
		CREATE TABLE a (x);
		CREATE TABLE b (id INTEGER PRIMARY KEY AUTOINCREMENT);
		CREATE TEMP TABLE c (id INTEGER, PRIMARY KEY (id AUTOINCREMENT));
		CREATE TABLE d (id INTEGER PRIMARY KEY AUTOINCREMENT);
	SQL

	assert_equal catalog.tables.map { |t| [t.schema, t.name] }, [["main", "a"], ["main", "b"], ["main", "sqlite_sequence"], ["temp", "c"], ["temp", "sqlite_sequence"], ["main", "d"]]
	assert_equal catalog.table("sqlite_sequence", schema: "main").columns, ["name", "seq"]
end

test "a catalog read from a database has its sqlite_sequence and sqlite_stat1" do
	db = SQLite3::Database.new(":memory:")
	db.execute_batch("CREATE TABLE a (id INTEGER PRIMARY KEY AUTOINCREMENT, b); CREATE INDEX ab ON a (b); ANALYZE")
	catalog = Plume::Catalog.from_sqlite(db)

	assert_equal catalog.tables.map(&:name).sort, ["a", "sqlite_sequence", "sqlite_stat1"]
	assert_equal Plume.reads("SELECT tbl, stat FROM sqlite_stat1", catalog:).tables.to_a, ["sqlite_stat1"]
ensure
	db&.close
end
