# База данных интернет-магазина · Online Retail II

Курсовой проект по PostgreSQL 18 охватывает продажи, возвраты и служебные корректировки британского магазина за декабрь 2009 — декабрь 2011 года. В проект входят схема данных, пакетная загрузка, разграничение доступа, семь аналитических запросов, Python CLI и измерение производительности.

| Участок | Аккаунт | Материалы |
|---|---|---|
| Аналитика | dariaadasha-dev | [Предметная область](docs/analysis/README.md), [карта данных](docs/analysis/data-map.md), [матрица доступа](docs/analysis/access.md), [аналитические задачи](docs/analysis/reports.md) |
| Администрирование | yanasl777 | [Роли, триггеры, аудит и мониторинг](docs/administration.md) |
| Разработка и сборка | ddddda001 | [Импорт](python/import_workbook.py), [доступ к PostgreSQL](python/db_access.py), [планы](evidence/plans/summary.json) |

[Пояснительная записка](report.pdf) · [ER-диаграмма](docs/diagrams/er_diagram.png) · [Потоки данных](docs/analysis/data_flow.png)

## Развёртывание

Нужны PostgreSQL 18 с пакетом contrib, клиентские команды PostgreSQL и Python 3.11+. Используйте отдельную учебную базу в кластере с четырьмя свободными именами групповых ролей. В упражнениях установки и замеров используется роль суперпользователя учебного кластера. Включите `pg_stat_statements` в параметре сервера `shared_preload_libraries` и перезапустите свой учебный экземпляр. Для обычной работы достаточно прикладной роли из матрицы.

Скачайте архив **Online Retail II** и распакуйте в родительский каталог файл `online_retail_II.xlsx`. Данные предоставлены Daqing Chen, UCI Machine Learning Repository, 2012, CC BY 4.0. В проекте устранены межлистовые повторы и построены нормализованные таблицы. [Датасет и лицензия](https://archive.ics.uci.edu/dataset/502/online%2Bretail%2Bii)

Запускайте команды из корня репозитория. Пример использует libpq-переменные `PGHOST`, `PGPORT`, `PGUSER` и `PGDATABASE`. Первые три задайте для своего сервера. Для Python также поддерживается `DATABASE_URL`. Секреты подключения храните в настройках окружения или в `.pgpass`.

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
export PGDATABASE=retail_course
createdb "$PGDATABASE"
psql -X -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION pg_stat_statements' -c 'CREATE EXTENSION pg_buffercache'
psql -X -v ON_ERROR_STOP=1 -f sql/schema.sql
python python/db_access.py load ../online_retail_II.xlsx
psql -X -v ON_ERROR_STOP=1 -f sql/setup_after_load.sql
python python/benchmark.py evidence/plans
```

Команда замера создаёт вторичные индексы. Если нужны только рабочая база и отчёты, после `setup_after_load.sql` выполните `psql -X -v ON_ERROR_STOP=1 -f sql/indexes.sql`. Для новой серии замеров нужна свежая база. При первом запуске загрузчик одной транзакцией выполняет COPY, преобразования, сверку сумм и регистрацию SHA-256. Повторный запуск с тем же файлом возвращает `already_loaded`. Изменённую книгу загружают в новую БД. Владельцу доступен журнал `retail.import_run`.

## Проверка и использование

```bash
python python/db_access.py load ../online_retail_II.xlsx
python python/db_access.py check
PGOPTIONS='-c role=sales_operator' python python/db_access.py customer 12346
PGOPTIONS='-c role=retail_analyst' python python/db_access.py export exports/customer_analytics.csv
psql -X -v ON_ERROR_STOP=1 -f tests/admin.sql
python tests/verify_access.py
python tests/verify_analytics.py ../online_retail_II.xlsx
PGOPTIONS='-c role=retail_analyst' psql -X -v ON_ERROR_STOP=1 -f sql/queries.sql
PGOPTIONS='-c role=db_admin' psql -X -v ON_ERROR_STOP=1 -f sql/statistics.sql
```

`set-registration CUSTOMER_ID YYYY-MM-DD` создаёт или обновляет дату регистрации одной карточки внутри транзакции. Команда предназначена для оператора. Тест Python выполняет вставку и обновление тестового клиента, вызывает ошибку ограничения и проверяет откат. После изменения операций обновите витрину командой `REFRESH MATERIALIZED VIEW CONCURRENTLY retail.customer_analytics` от имени владельца или администратора. Экспорт читает снимок последнего обновления. Проверка CSV сравнивает заголовок, каждую строку и каждое поле с запросом к витрине.

## Контроль загрузки

| Показатель | Результат |
|---|---:|
| Строк двух листов книги | 525 461 + 541 910 = 1 067 371 |
| Межлистовых совпадений, снятых попарно | 22 523 |
| Позиций в базе | 1 044 848 |
| Строк продаж / возвратов / прочих операций | 1 022 284 / 19 164 / 3 400 |
| Валовые продажи, GBP | 20 522 679,858 |
| Строки возвратов со знаком, GBP | −1 465 677,230 |
| Сумма всех позиций после обработки, GBP | 18 909 762,118 |

Повторы внутри листа сохранены. Для одинаковых строк на двух листах взята максимальная кратность по всем восьми полям. Книга содержит служебные операции, поэтому для сверки полной суммы нужны также 3 400 прочих строк. Координаты позиций связывают базу с исходной книгой. В таблицах сохранены цены с дробями пенни. [Контрольные суммы импорта](evidence/import.json)

## Эффект индексов на PostgreSQL 18.7

Сначала из shared_buffers вытеснялись отношения учебной схемы через pg_buffercache. Кэш ОС сохранялся. После первого выполнения и прогрева снимались три плана. Ниже приведена медиана. Параллельное исполнение и JIT отключены, work_mem составляет 96 МБ, shared_buffers — 512 МБ.

| Запрос | До → после, мс | Буферные попадания до → после | Чтения после вытеснения до → после | Сканирование после и использованный проектный индекс |
|---|---:|---:|---:|---|
| Q1 | 551.193 → 254.175 | 27629 → 9187 | 14110 → 7763 | CTE Scan, Index Scan, Seq Scan, Subquery Scan → CTE Scan, Index Only Scan, Index Scan, Seq Scan, Subquery Scan; retail_pending_customer, retail_sales_date |
| Q2 | 448.153 → 437.663 | 13570 → 13570 | 13570 → 13570 | Seq Scan, Subquery Scan → Seq Scan, Subquery Scan; последовательное чтение |
| Q3 | 717.679 → 731.249 | 13520 → 13520 | 13520 → 13520 | Seq Scan → Seq Scan; последовательное чтение |
| Q5 | 3.452 → 3.486 | 286 → 286 | 286 → 286 | Seq Scan → Seq Scan; последовательное чтение |
| Q7 | 432.781 → 333.539 | 13563 → 28400 | 13563 → 4872 | Seq Scan → Index Only Scan, Index Scan; retail_sales_customer_date |

Q1 использует индекс дат и частичный индекс открытых счетов. Q7 читает индекс по клиенту и дате. В Q2, Q3 и Q5 требуется широкая агрегация, и планировщик сохраняет последовательное сканирование. Разброс времени при неизменном плане не подтверждает ускорение от индекса. В каталоге evidence/plans сохранены все исходные планы, в том числе первый запуск после вытеснения буферов.

Паттерн интеграции — пакетная переливка через staging с версией SHA-256. COPY заполняет временную таблицу, оконные запросы сохраняют кратность, а единая транзакция публикует данные и запись версии.
