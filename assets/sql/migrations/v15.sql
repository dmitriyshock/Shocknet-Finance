-- Preserve the identities and history of v14. Virtual columns keep older read paths compatible.

CREATE TABLE accounts_v15 (
    id TEXT NOT NULL PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    groupName TEXT,
    iniValueMinor INTEGER NOT NULL CHECK((typeof(iniValueMinor) = 'integer' AND iniValueMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    iniValueScale INTEGER NOT NULL CHECK(iniValueScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    iniValue REAL NOT NULL GENERATED ALWAYS AS (iniValueMinor * 1.0 / iniValueScale) VIRTUAL,
    date TEXT NOT NULL,
    description TEXT,
    type TEXT NOT NULL CHECK(type IN ('money', 'investment')),
    isSaving INTEGER NOT NULL DEFAULT 0,
    trackingMode TEXT NOT NULL DEFAULT 'transactions' CHECK(trackingMode IN ('transactions', 'holdings')),
    iconId TEXT NOT NULL,
    displayOrder INTEGER NOT NULL,
    color TEXT,
    closingDate TEXT,
    currencyId TEXT NOT NULL REFERENCES currencies(code) ON DELETE CASCADE ON UPDATE CASCADE,
    iban TEXT,
    swift TEXT
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=currencyId),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS iniValueUnits
  FROM accounts AS src
)
INSERT INTO accounts_v15(id,name,iniValueMinor,iniValueScale,date,description,type,isSaving,trackingMode,iconId,displayOrder,color,closingDate,currencyId,iban,swift,groupName)
SELECT id,
  name,
  CAST(ROUND(iniValue * (CASE WHEN ABS(iniValue * iniValueUnits - ROUND(iniValue * iniValueUnits)) > 0.000001 THEN 100000000 ELSE iniValueUnits END)) AS INTEGER),
  CASE WHEN ABS(iniValue * iniValueUnits - ROUND(iniValue * iniValueUnits)) > 0.000001 THEN 100000000 ELSE iniValueUnits END,
  date,
  description,
  type,
  isSaving,
  trackingMode,
  iconId,
  displayOrder,
  color,
  closingDate,
  currencyId,
  iban,
  swift,
  groupName
FROM scaled;

DROP TABLE accounts;

ALTER TABLE accounts_v15 RENAME TO accounts;

CREATE TABLE transactions_v15 (
  id TEXT NOT NULL PRIMARY KEY,
  date TEXT NOT NULL,
  accountID TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE ON UPDATE CASCADE,
  valueMinor INTEGER NOT NULL CHECK((typeof(valueMinor) = 'integer' AND valueMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    valueScale INTEGER NOT NULL CHECK(valueScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    value REAL NOT NULL GENERATED ALWAYS AS (valueMinor * 1.0 / valueScale) VIRTUAL,
  title TEXT,
  notes TEXT,
  type TEXT NOT NULL CHECK(type IN ('E', 'I', 'T', 'N')),
  assetID TEXT REFERENCES assets(id) ON DELETE SET NULL ON UPDATE CASCADE,
  securityID TEXT REFERENCES securities(id) ON DELETE SET NULL ON UPDATE CASCADE,
  quantity REAL,
  pricePerUnit REAL,
  status TEXT CHECK(status IN ('V', 'P', 'R', 'U')),
  categoryID TEXT REFERENCES categories(id) ON DELETE CASCADE ON UPDATE CASCADE,
  debtId TEXT REFERENCES debts(id) ON DELETE SET NULL ON UPDATE CASCADE,
  receivingAccountID TEXT REFERENCES accounts(id) ON DELETE CASCADE ON UPDATE CASCADE,
  valueInDestinyMinor INTEGER CHECK((typeof(valueInDestinyMinor) = 'integer' AND valueInDestinyMinor BETWEEN -9007199254740991 AND 9007199254740991) OR valueInDestinyMinor IS NULL),
    valueInDestinyScale INTEGER NOT NULL CHECK(valueInDestinyScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    valueInDestiny REAL GENERATED ALWAYS AS (valueInDestinyMinor * 1.0 / valueInDestinyScale) VIRTUAL,
  isHidden INTEGER NOT NULL DEFAULT 0,
  locLatitude REAL,
  locLongitude REAL,
  locAddress TEXT,
  intervalPeriod TEXT CHECK(intervalPeriod IN ('day','week','month','year')),
  intervalEach INTEGER,
  endDate TEXT,
  remainingTransactions INTEGER,
  CHECK (
    (type = 'N' AND (assetID IS NOT NULL OR securityID IS NOT NULL) AND receivingAccountID IS NULL AND categoryID IS NULL AND valueInDestiny IS NULL)
    OR
    (type != 'N' AND ((receivingAccountID IS NULL) != (categoryID IS NULL)))
  ),
  CHECK ((intervalPeriod IS NULL) == (intervalEach IS NULL)),
  CHECK ((intervalPeriod IS NOT NULL) OR (endDate IS NULL)),
  CHECK ((intervalPeriod IS NOT NULL) OR (remainingTransactions IS NULL)),
  CHECK ((locLongitude IS NULL AND locLatitude IS NULL) OR (locLongitude IS NOT NULL AND locLatitude IS NOT NULL)),
  CHECK ((locAddress IS NULL) OR (locLatitude IS NOT NULL AND locLongitude IS NOT NULL)),
  CHECK (categoryID IS NULL OR valueInDestiny IS NULL)
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT currencyId FROM accounts WHERE id=src.accountID)),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS valueUnits,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT currencyId FROM accounts WHERE id=src.receivingAccountID)),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS valueInDestinyUnits
  FROM transactions AS src
)
INSERT INTO transactions_v15(id,date,accountID,valueMinor,valueScale,title,notes,type,assetID,securityID,quantity,pricePerUnit,status,categoryID,debtId,receivingAccountID,valueInDestinyMinor,valueInDestinyScale,isHidden,locLatitude,locLongitude,locAddress,intervalPeriod,intervalEach,endDate,remainingTransactions)
SELECT id,
  date,
  accountID,
  CAST(ROUND(value * (CASE WHEN ABS(value * valueUnits - ROUND(value * valueUnits)) > 0.000001 THEN 100000000 ELSE valueUnits END)) AS INTEGER),
  CASE WHEN ABS(value * valueUnits - ROUND(value * valueUnits)) > 0.000001 THEN 100000000 ELSE valueUnits END,
  title,
  notes,
  type,
  assetID,
  securityID,
  quantity,
  pricePerUnit,
  status,
  categoryID,
  debtId,
  receivingAccountID,
  CAST(ROUND(valueInDestiny * (CASE WHEN ABS(valueInDestiny * valueInDestinyUnits - ROUND(valueInDestiny * valueInDestinyUnits)) > 0.000001 THEN 100000000 ELSE valueInDestinyUnits END)) AS INTEGER),
  CASE WHEN ABS(valueInDestiny * valueInDestinyUnits - ROUND(valueInDestiny * valueInDestinyUnits)) > 0.000001 THEN 100000000 ELSE valueInDestinyUnits END,
  isHidden,
  locLatitude,
  locLongitude,
  locAddress,
  intervalPeriod,
  intervalEach,
  endDate,
  remainingTransactions
FROM scaled;

DROP TABLE transactions;

ALTER TABLE transactions_v15 RENAME TO transactions;

CREATE TABLE assets_v15 (
    id TEXT NOT NULL PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    description TEXT,
    currencyId TEXT NOT NULL REFERENCES currencies(code) ON DELETE CASCADE ON UPDATE CASCADE,
    initialValueMinor INTEGER NOT NULL CHECK((typeof(initialValueMinor) = 'integer' AND initialValueMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    initialValueScale INTEGER NOT NULL CHECK(initialValueScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    initialValue REAL NOT NULL GENERATED ALWAYS AS (initialValueMinor * 1.0 / initialValueScale) VIRTUAL,
    creationDate TEXT NOT NULL,
    assetType TEXT NOT NULL DEFAULT 'other' CHECK(assetType IN ('real_estate', 'vehicle', 'precious_metal', 'jewelry_art', 'other')),
    linkedDebtId TEXT REFERENCES debts(id) ON DELETE SET NULL ON UPDATE CASCADE
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=currencyId),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS initialValueUnits
  FROM assets AS src
)
INSERT INTO assets_v15(id,name,description,currencyId,initialValueMinor,initialValueScale,creationDate,assetType,linkedDebtId)
SELECT id,
  name,
  description,
  currencyId,
  CAST(ROUND(initialValue * (CASE WHEN ABS(initialValue * initialValueUnits - ROUND(initialValue * initialValueUnits)) > 0.000001 THEN 100000000 ELSE initialValueUnits END)) AS INTEGER),
  CASE WHEN ABS(initialValue * initialValueUnits - ROUND(initialValue * initialValueUnits)) > 0.000001 THEN 100000000 ELSE initialValueUnits END,
  creationDate,
  assetType,
  linkedDebtId
FROM scaled;

DROP TABLE assets;

ALTER TABLE assets_v15 RENAME TO assets;

CREATE TABLE assetValuations_v15 (
    id TEXT NOT NULL PRIMARY KEY,
    assetId TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE ON UPDATE CASCADE,
    date TEXT NOT NULL,
    valueMinor INTEGER NOT NULL CHECK((typeof(valueMinor) = 'integer' AND valueMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    valueScale INTEGER NOT NULL CHECK(valueScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    value REAL NOT NULL GENERATED ALWAYS AS (valueMinor * 1.0 / valueScale) VIRTUAL
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT currencyId FROM assets WHERE id=src.assetId)),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS valueUnits
  FROM assetValuations AS src
)
INSERT INTO assetValuations_v15(id,assetId,date,valueMinor,valueScale)
SELECT id,
  assetId,
  date,
  CAST(ROUND(value * (CASE WHEN ABS(value * valueUnits - ROUND(value * valueUnits)) > 0.000001 THEN 100000000 ELSE valueUnits END)) AS INTEGER),
  CASE WHEN ABS(value * valueUnits - ROUND(value * valueUnits)) > 0.000001 THEN 100000000 ELSE valueUnits END
FROM scaled;

DROP TABLE assetValuations;

ALTER TABLE assetValuations_v15 RENAME TO assetValuations;

CREATE UNIQUE INDEX idx_assetValuations_assetId_date ON assetValuations(assetId, date DESC);

CREATE TABLE accountSnapshots_v15 (
    id TEXT NOT NULL PRIMARY KEY,
    accountID TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE ON UPDATE CASCADE,
    date TEXT NOT NULL,
    cashMinor INTEGER NOT NULL CHECK((typeof(cashMinor) = 'integer' AND cashMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    cashScale INTEGER NOT NULL CHECK(cashScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    cash REAL NOT NULL GENERATED ALWAYS AS (cashMinor * 1.0 / cashScale) VIRTUAL,
    UNIQUE(accountID, date)
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT currencyId FROM accounts WHERE id=src.accountID)),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS cashUnits
  FROM accountSnapshots AS src
)
INSERT INTO accountSnapshots_v15(id,accountID,date,cashMinor,cashScale)
SELECT id,
  accountID,
  date,
  CAST(ROUND(cash * (CASE WHEN ABS(cash * cashUnits - ROUND(cash * cashUnits)) > 0.000001 THEN 100000000 ELSE cashUnits END)) AS INTEGER),
  CASE WHEN ABS(cash * cashUnits - ROUND(cash * cashUnits)) > 0.000001 THEN 100000000 ELSE cashUnits END
FROM scaled;

DROP TABLE accountSnapshots;

ALTER TABLE accountSnapshots_v15 RENAME TO accountSnapshots;

CREATE TABLE budgets_v15 (
  id TEXT NOT NULL PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  limitAmountMinor INTEGER NOT NULL CHECK((typeof(limitAmountMinor) = 'integer' AND limitAmountMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    limitAmountScale INTEGER NOT NULL CHECK(limitAmountScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    limitAmount REAL NOT NULL GENERATED ALWAYS AS (limitAmountMinor * 1.0 / limitAmountScale) VIRTUAL,
  intervalPeriod TEXT CHECK(intervalPeriod IN ('day','week','month','year')),
  startDate TEXT,
  endDate TEXT,
  filterID TEXT NOT NULL REFERENCES transactionFilterSets(id) ON DELETE CASCADE ON UPDATE CASCADE,
  CHECK ((startDate IS NULL AND endDate IS NULL) != (intervalPeriod IS NULL))
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT settingValue FROM userSettings WHERE settingKey='preferredCurrency')),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS limitAmountUnits
  FROM budgets AS src
)
INSERT INTO budgets_v15(id,name,limitAmountMinor,limitAmountScale,intervalPeriod,startDate,endDate,filterID)
SELECT id,
  name,
  CAST(ROUND(limitAmount * (CASE WHEN ABS(limitAmount * limitAmountUnits - ROUND(limitAmount * limitAmountUnits)) > 0.000001 THEN 100000000 ELSE limitAmountUnits END)) AS INTEGER),
  CASE WHEN ABS(limitAmount * limitAmountUnits - ROUND(limitAmount * limitAmountUnits)) > 0.000001 THEN 100000000 ELSE limitAmountUnits END,
  intervalPeriod,
  startDate,
  endDate,
  filterID
FROM scaled;

DROP TABLE budgets;

ALTER TABLE budgets_v15 RENAME TO budgets;

CREATE TABLE goals_v15 (
  id TEXT NOT NULL PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  amountMinor INTEGER NOT NULL CHECK((typeof(amountMinor) = 'integer' AND amountMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    amountScale INTEGER NOT NULL CHECK(amountScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    amount REAL NOT NULL GENERATED ALWAYS AS (amountMinor * 1.0 / amountScale) VIRTUAL,
  initialAmountMinor INTEGER NOT NULL CHECK((typeof(initialAmountMinor) = 'integer' AND initialAmountMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    initialAmountScale INTEGER NOT NULL CHECK(initialAmountScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    initialAmount REAL NOT NULL GENERATED ALWAYS AS (initialAmountMinor * 1.0 / initialAmountScale) VIRTUAL,
  startDate TEXT NOT NULL,
  endDate TEXT,
  type INTEGER NOT NULL CHECK(type IN (0, 1)),
  filterID TEXT NOT NULL REFERENCES transactionFilterSets(id) ON DELETE CASCADE ON UPDATE CASCADE
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT settingValue FROM userSettings WHERE settingKey='preferredCurrency')),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS amountUnits,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=(SELECT settingValue FROM userSettings WHERE settingKey='preferredCurrency')),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS initialAmountUnits
  FROM goals AS src
)
INSERT INTO goals_v15(id,name,amountMinor,amountScale,initialAmountMinor,initialAmountScale,startDate,endDate,type,filterID)
SELECT id,
  name,
  CAST(ROUND(amount * (CASE WHEN ABS(amount * amountUnits - ROUND(amount * amountUnits)) > 0.000001 THEN 100000000 ELSE amountUnits END)) AS INTEGER),
  CASE WHEN ABS(amount * amountUnits - ROUND(amount * amountUnits)) > 0.000001 THEN 100000000 ELSE amountUnits END,
  CAST(ROUND(initialAmount * (CASE WHEN ABS(initialAmount * initialAmountUnits - ROUND(initialAmount * initialAmountUnits)) > 0.000001 THEN 100000000 ELSE initialAmountUnits END)) AS INTEGER),
  CASE WHEN ABS(initialAmount * initialAmountUnits - ROUND(initialAmount * initialAmountUnits)) > 0.000001 THEN 100000000 ELSE initialAmountUnits END,
  startDate,
  endDate,
  type,
  filterID
FROM scaled;

DROP TABLE goals;

ALTER TABLE goals_v15 RENAME TO goals;

CREATE TABLE debts_v15 (
    id TEXT NOT NULL PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    type INTEGER NOT NULL CHECK(type IN (0, 1)),
    iconId TEXT NOT NULL,
    currencyId TEXT NOT NULL REFERENCES currencies(code) ON DELETE CASCADE ON UPDATE CASCADE,
    initialAmountMinor INTEGER NOT NULL CHECK((typeof(initialAmountMinor) = 'integer' AND initialAmountMinor BETWEEN -9007199254740991 AND 9007199254740991)),
    initialAmountScale INTEGER NOT NULL CHECK(initialAmountScale IN (1,10,100,1000,10000,100000,1000000,10000000,100000000)),
    initialAmount REAL NOT NULL GENERATED ALWAYS AS (initialAmountMinor * 1.0 / initialAmountScale) VIRTUAL,
    startDate TEXT NOT NULL,
    endDate TEXT
);

WITH scaled AS (
  SELECT src.*,
  CASE COALESCE((SELECT decimalPlaces FROM currencies WHERE code=currencyId),2) WHEN 0 THEN 1 WHEN 1 THEN 10 WHEN 2 THEN 100 WHEN 3 THEN 1000 WHEN 4 THEN 10000 WHEN 5 THEN 100000 WHEN 6 THEN 1000000 WHEN 7 THEN 10000000 WHEN 8 THEN 100000000 ELSE 100 END AS initialAmountUnits
  FROM debts AS src
)
INSERT INTO debts_v15(id,name,type,iconId,currencyId,initialAmountMinor,initialAmountScale,startDate,endDate)
SELECT id,
  name,
  type,
  iconId,
  currencyId,
  CAST(ROUND(initialAmount * (CASE WHEN ABS(initialAmount * initialAmountUnits - ROUND(initialAmount * initialAmountUnits)) > 0.000001 THEN 100000000 ELSE initialAmountUnits END)) AS INTEGER),
  CASE WHEN ABS(initialAmount * initialAmountUnits - ROUND(initialAmount * initialAmountUnits)) > 0.000001 THEN 100000000 ELSE initialAmountUnits END,
  startDate,
  endDate
FROM scaled;

DROP TABLE debts;

ALTER TABLE debts_v15 RENAME TO debts;


-- Each payment is an existing ledger row. A receipt can document several payments.
CREATE TABLE sf_batches (
    id TEXT NOT NULL PRIMARY KEY,
    source TEXT NOT NULL,
    created TEXT NOT NULL,
    undone INTEGER NOT NULL DEFAULT 0 CHECK(undone IN (0,1))
);

CREATE TABLE sf_receipts (
    id TEXT NOT NULL PRIMARY KEY,
    merchant TEXT NOT NULL,
    purchased TEXT NOT NULL,
    inn TEXT,
    total_minor INTEGER NOT NULL CHECK(total_minor > 0),
    discount_minor INTEGER NOT NULL DEFAULT 0 CHECK(discount_minor >= 0),
    payment TEXT,
    fn TEXT,
    fd TEXT,
    fp TEXT,
    source TEXT NOT NULL,
    currency TEXT NOT NULL REFERENCES currencies(code) ON UPDATE CASCADE,
    refund INTEGER NOT NULL DEFAULT 0 CHECK(refund IN (0,1)),
    original_id TEXT REFERENCES sf_receipts(id) ON DELETE SET NULL,
    batch_id TEXT REFERENCES sf_batches(id),
    verified INTEGER NOT NULL DEFAULT 0 CHECK(verified IN (0,1))
);

CREATE UNIQUE INDEX sf_fiscal ON sf_receipts(fn,fd,fp)
    WHERE fn IS NOT NULL AND fd IS NOT NULL AND fp IS NOT NULL;
CREATE INDEX sf_purchased ON sf_receipts(purchased);

CREATE TABLE sf_items (
    id TEXT NOT NULL PRIMARY KEY,
    receipt_id TEXT NOT NULL REFERENCES sf_receipts(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    normalized TEXT NOT NULL,
    qty_micros INTEGER CHECK(qty_micros > 0),
    unit TEXT,
    unit_minor INTEGER CHECK(unit_minor >= 0),
    total_minor INTEGER NOT NULL CHECK(total_minor >= 0),
    discount_minor INTEGER NOT NULL DEFAULT 0 CHECK(discount_minor >= 0),
    allocated_minor INTEGER NOT NULL CHECK(allocated_minor >= 0),
    category_id TEXT REFERENCES categories(id) ON DELETE SET NULL ON UPDATE CASCADE
);

CREATE INDEX sf_items_receipt ON sf_items(receipt_id);
CREATE INDEX sf_items_product ON sf_items(normalized);

CREATE TABLE sf_ledger (
    tx TEXT NOT NULL PRIMARY KEY REFERENCES transactions(id) ON DELETE CASCADE ON UPDATE CASCADE,
    receipt_id TEXT REFERENCES sf_receipts(id) ON DELETE SET NULL,
    source TEXT NOT NULL,
    merchant TEXT NOT NULL,
    inn TEXT,
    kind TEXT NOT NULL CHECK(kind IN ('expense','income','transfer','refund')),
    one_off INTEGER NOT NULL DEFAULT 0 CHECK(one_off IN (0,1)),
    subscription INTEGER NOT NULL DEFAULT 0 CHECK(subscription IN (0,1)),
    refund_of TEXT REFERENCES transactions(id) ON DELETE SET NULL ON UPDATE CASCADE,
    batch_id TEXT REFERENCES sf_batches(id)
);

CREATE INDEX sf_receipt_links ON sf_ledger(receipt_id);
CREATE INDEX sf_ledger_batch ON sf_ledger(batch_id);

-- Strong identifiers only. Heuristic similarity must never be unique.
CREATE TABLE sf_claims (
    fingerprint TEXT NOT NULL PRIMARY KEY,
    tx TEXT NOT NULL REFERENCES transactions(id) ON UPDATE CASCADE ON DELETE CASCADE,
    batch_id TEXT REFERENCES sf_batches(id)
);
CREATE INDEX sf_claim_tx ON sf_claims(tx);

CREATE TABLE sf_imports (
    id TEXT NOT NULL PRIMARY KEY,
    source TEXT NOT NULL,
    account_key TEXT,
    message_id TEXT,
    created TEXT NOT NULL,
    subject TEXT NOT NULL,
    reason TEXT,
    state TEXT NOT NULL CHECK(state IN ('imported','review','duplicate','failed','ignored','undone')),
    payload TEXT,
    tx TEXT REFERENCES transactions(id) ON UPDATE CASCADE ON DELETE SET NULL,
    candidate TEXT REFERENCES transactions(id) ON UPDATE CASCADE ON DELETE SET NULL,
    batch_id TEXT REFERENCES sf_batches(id)
);
CREATE INDEX sf_import_status ON sf_imports(state,created);
CREATE UNIQUE INDEX sf_message ON sf_imports(account_key,message_id)
    WHERE account_key IS NOT NULL AND message_id IS NOT NULL;

CREATE TABLE sf_rules (
    id TEXT NOT NULL PRIMARY KEY,
    target TEXT NOT NULL CHECK(target IN ('merchant','item','sender','recipient','description')),
    pattern TEXT NOT NULL CHECK(length(pattern) BETWEEN 1 AND 160),
    category_id TEXT NOT NULL REFERENCES categories(id) ON UPDATE CASCADE ON DELETE CASCADE,
    priority INTEGER NOT NULL,
    UNIQUE (target,pattern)
);

CREATE TABLE sf_corrections (
    id TEXT NOT NULL PRIMARY KEY,
    target TEXT NOT NULL,
    normalized TEXT NOT NULL,
    previous_id TEXT REFERENCES categories(id) ON DELETE SET NULL ON UPDATE CASCADE,
    category_id TEXT NOT NULL REFERENCES categories(id) ON DELETE CASCADE ON UPDATE CASCADE,
    changed TEXT NOT NULL
);
CREATE INDEX sf_learned ON sf_corrections(target,normalized,changed);

CREATE TABLE sf_settings (
    name TEXT NOT NULL PRIMARY KEY,
    setting TEXT NOT NULL
);

CREATE TABLE sf_sync (
    id TEXT NOT NULL PRIMARY KEY,
    account_id TEXT REFERENCES accounts(id) ON DELETE SET NULL ON UPDATE CASCADE,
    cursor TEXT,
    next_page TEXT,
    since TEXT,
    until_date TEXT,
    senders TEXT NOT NULL DEFAULT '',
    frequency INTEGER NOT NULL DEFAULT 30 CHECK(frequency >= 15),
    enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0,1)),
    last_success TEXT,
    last_error TEXT
);

CREATE TABLE sf_threads (
    id TEXT NOT NULL PRIMARY KEY,
    title TEXT NOT NULL,
    updated TEXT NOT NULL
);

CREATE TABLE sf_messages (
    id TEXT NOT NULL PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES sf_threads(id) ON DELETE CASCADE,
    created TEXT NOT NULL,
    role TEXT NOT NULL CHECK(role IN ('user','assistant')),
    content TEXT NOT NULL,
    data TEXT
);
CREATE INDEX sf_message_order ON sf_messages(thread_id,created);

CREATE TABLE sf_cards (
    id TEXT NOT NULL PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE ON UPDATE CASCADE,
    label TEXT NOT NULL,
    suffix TEXT CHECK(length(suffix) = 4 AND suffix NOT GLOB '*[^0-9]*')
);
