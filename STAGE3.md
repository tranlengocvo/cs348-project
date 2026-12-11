# CS 348 Project — Stage 3 Discussion

Application: **IT Asset Management** (Python + Flask + SQLite).
Talking points for the Stage 3 demo. Every claim is backed by code in this
repo or by output you can reproduce with the commands shown.

- **Live app (Google Cloud Compute Engine):** http://136.65.228.193/
- **Code:** https://github.com/tranlengocvo/cs348-project

---

## 1.a — SQL Injection protection (7%)

**Method: parameterized queries** (the DB-API's form of prepared statements).
Every SQL statement that contains user input uses `?` placeholders, and the
values are passed separately to `execute()`. The `sqlite3` driver binds them
as data, so user input is never parsed as SQL.

Create an asset (`app.py`, `add_asset`):

```python
conn.execute(
    "INSERT INTO asset (asset_name, serial_number, category_id, assigned_to, "
    " purchase_date, price, status) VALUES (?, ?, ?, ?, ?, ?, ?)",
    (form["asset_name"].strip(), form["serial_number"].strip(), ...),
)
```

The report builds its WHERE clause dynamically (`app.py`, `report`), but only
*fixed* SQL fragments written by me are concatenated. The user's values only
ever go into `params`:

```python
if category_id:
    where.append("a.category_id = ?")   # fixed text with a placeholder
    params.append(category_id)          # user value, bound by the driver
...
conn.execute(f"SELECT ... {where_sql} ...", params)
```

Extra layers:
- Route parameters are typed by Flask (`/assets/<int:asset_id>/edit`), so a
  non-integer ID never reaches the database (Flask returns 404).
- Jinja2 templates auto-escape output, which protects against HTML/script
  injection (XSS) when stored text is displayed.
- `CHECK` constraints in `schema.sql` reject invalid values (negative price,
  unknown status) even if a request bypasses the HTML form.

**Demo:** open `/report?category_id=1); DROP TABLE asset;--`. The page loads
with no results and the `asset` table still exists, because the whole string
was treated as one value to compare against `category_id`.

---

## 1.b — Indexes (6%)

All indexes are in `schema.sql`. The FAQ asks that the report and the queries
that fill drop-downs be supported by indexes; every one of those is covered.

| Index | Query it supports | Where the query runs |
|-------|-------------------|----------------------|
| `idx_asset_purchase_date` on `asset(purchase_date)` | `... WHERE a.purchase_date >= ? AND a.purchase_date <= ?` | **Asset Report** (Req 2), "Purchased from / to" filter |
| `idx_asset_category` on `asset(category_id)` | `... WHERE a.category_id = ?` | **Asset Report**, category drop-down filter |
| `idx_asset_assigned` on `asset(assigned_to)` | `SELECT ... FROM asset WHERE assigned_to = ?` (SQLite runs this internally to enforce the foreign key) | Foreign-key check when an employee is deleted or changed; future "assets of one employee" page. *Not* used by the report join, which looks up `employee` by its primary key. |
| `idx_asset_tag_tag` on `asset_tag(tag_id)` | `WHERE tag_id = ?` (the composite PK starts with `asset_id`, so it can't answer this) | `ON DELETE CASCADE` / FK check when a tag is removed |
| `idx_employee_name` on `employee(name, department)` | `SELECT employee_id, name, department FROM employee ORDER BY name` | **"Assigned to" drop-down** on the Add/Edit asset form (every load) |
| automatic index on `category(name)` (from `UNIQUE`) | `SELECT category_id, name FROM category ORDER BY name` | **Category drop-down** on the report and the asset form |
| automatic index on `tag(name)` (from `UNIQUE`) | `SELECT tag_id, name FROM tag ORDER BY name` | **Tag check-boxes** on the asset form |
| composite PK `asset_tag(asset_id, tag_id)` | `DELETE FROM asset_tag WHERE asset_id = ?` / `SELECT tag_id FROM asset_tag WHERE asset_id = ?` | Edit asset (replace tags, pre-check boxes) |

**Justification:** the report is the main read query and filters on purchase
date and category, so both columns are indexed. The drop-downs run on every
page load; their indexes are *covering* (they contain every selected column,
already sorted), so SQLite never reads the table and never sorts. I did not
index `price` because SQLite uses one index per table for this query and the
date range is the more selective filter for a date-based report.

**Proof** — `EXPLAIN QUERY PLAN` output (run with `sqlite3 assets.db`):

```
Report, date range   -> SEARCH asset USING INDEX idx_asset_purchase_date (purchase_date>? AND purchase_date<?)
Report, category     -> SEARCH asset USING INDEX idx_asset_category (category_id=?)
Category drop-down   -> SCAN category USING COVERING INDEX sqlite_autoindex_category_1
Tag check-boxes      -> SCAN tag USING COVERING INDEX sqlite_autoindex_tag_1
Employee drop-down   -> SCAN employee USING COVERING INDEX idx_employee_name
Tag delete cascade   -> SEARCH asset_tag USING INDEX idx_asset_tag_tag (tag_id=?)
FK check (employee) -> SEARCH asset USING COVERING INDEX idx_asset_assigned (assigned_to=?)
```

Without an index the plan says `SCAN asset` (read every row) and, for
`ORDER BY`, `USE TEMP B-TREE FOR ORDER BY` (sort in memory).

---

## 1.c — Transactions, concurrency, and isolation level (6%)

**Where a transaction is needed.** Creating or editing an asset writes to two
tables: one `asset` row plus several `asset_tag` rows. Either all of them are
saved or none are; an asset with half of its tags would be inconsistent.

```python
try:
    cur = conn.execute("INSERT INTO asset ...")            # 1st statement
    for tid in tag_ids:
        conn.execute("INSERT INTO asset_tag ...", ...)     # 2nd..nth
    conn.commit()        # all changes become permanent together
except Exception:
    conn.rollback()      # any error: undo every statement above
```

`edit_asset` is the same: `UPDATE asset`, `DELETE` the old tags, `INSERT` the
new tags, then one `commit()`. `db.py` opens the connection with
`isolation_level="DEFERRED"`, so Python issues `BEGIN` before the first
`INSERT/UPDATE/DELETE` and nothing is visible to other users until `commit()`.

**Concurrency in this app.** On the cloud VM, gunicorn runs **2 worker
processes**, each with its own database connection, so two users really can
write at the same time. SQLite allows many readers but only **one writer at a
time**: the second writer waits for the lock. `db.py` sets `timeout=10`, so it
waits up to 10 seconds instead of failing with "database is locked".
I tested this with 20 simultaneous "create asset" requests: all 20 returned
success, and the database had exactly 20 new assets and 40 tag rows.

**Isolation level: SERIALIZABLE.** SQLite's transactions are serializable
because it actually serializes the writes (see sqlite.org/isolation.html).
That means no dirty reads, no non-repeatable reads, and no phantoms. A user
running the report never sees an asset whose tags are only half saved.

Why this is the right choice here: writes are short (a few rows), so making
writers take turns costs milliseconds, and asset records involve money
(price/total value), so correctness matters more than write throughput.

**If many users wrote at once (scaling discussion):**
- Start write transactions with `BEGIN IMMEDIATE` so a transaction takes the
  write lock up front instead of failing halfway when it tries to upgrade a
  read lock.
- Enable WAL mode (`PRAGMA journal_mode=WAL`) so the report (readers) never
  waits for a writer.
- Example of a race to watch: two admins assign the same laptop to different
  employees at the same time. With serializable transactions the second
  update simply runs after the first; the last one wins, and no data is
  corrupted. Preventing the "lost update" from the user's view would need an
  optimistic check, e.g. `UPDATE ... WHERE asset_id = ? AND assigned_to = <value the form loaded>`.
- For a large multi-user deployment I would move to PostgreSQL (Cloud SQL),
  which supports row-level locking and lets me choose `READ COMMITTED`
  for the report and `SERIALIZABLE` for the asset edits.

---

## Changes since Stage 2 (FAQ #6)

- Added `idx_employee_name` so the "Assigned to" drop-down is index-supported.
- `SECRET_KEY` and the database path now come from environment variables, so
  no secrets are in GitHub and the cloud database lives outside the code folder.
- Added `timeout=10` on the SQLite connection for concurrent writers.
- Added `gunicorn` and the `deploy/` folder for the Google Cloud deployment.

## Known limitations (FAQ #4)

- No login: anyone with the URL can edit data (fine for grading; a real system
  would need authentication and roles).
- The live app uses HTTP, not HTTPS, because it has no domain name.
- SQLite allows only one writer at a time (see 1.c).

---

## Cloud deployment (extra credit)

Google Cloud **Compute Engine** VM (`e2-micro`, Debian 12). The Flask app and
the SQLite database are both on the VM: nginx (port 80) → gunicorn
(127.0.0.1:8000) → `/var/lib/cs348/assets.db` on the VM's persistent disk.

Why Compute Engine and not App Engine: App Engine's file system is read-only
except `/tmp`, which is stored in RAM and deleted when the instance stops, so
a SQLite file there would lose the TA's changes. A VM disk keeps them.

Security (FAQ #3, students' MySQL servers got hacked): there is no database
port open to the internet at all, because SQLite is a file, not a server.
The firewall only allows HTTP (80) and SSH (22). The app runs as an
unprivileged `cs348` user that can write only to `/var/lib/cs348`.
Full steps: `DEPLOY.md`.

---

## AI Usage

- **Tools used:** Kiro (AI coding assistant).
- **What it helped with:** Flask route and HTML template scaffolding, the SQL
  schema and sample data, the deployment scripts (`deploy/`), and drafts of
  these documents.
- **How I verified and modified the output:**
  - Ran the app and tested create → edit → delete, checking the `asset_tag`
    rows and that `ON DELETE CASCADE` removed them.
  - Ran the report before and after changing data.
  - Tried a SQL-injection string on the report and confirmed the table survived.
  - Ran `EXPLAIN QUERY PLAN` to confirm each index is actually used; added
    `idx_employee_name` after the plan showed the drop-down was not covered.
  - Ran 20 concurrent writes against gunicorn to check the locking behavior.
  - Checked the Flask SQLite pattern, Python `sqlite3` transaction handling,
    SQLite's isolation guarantees, and App Engine's `/tmp` behavior against
    the official documentation (flask.palletsprojects.com, docs.python.org,
    sqlite.org, cloud.google.com).
  - Changed the original theme: the first draft copied the Stage 1 sample
    (clubs/meetings), which the assignment does not allow, so I switched to
    my own IT Asset Management idea.
