# CI и локальные проверки

Документ описывает SQLFluff-линтинг и сбор покрытия .NET в CI SmartCookbook,
правила конфигурации и способы повторить проверки локально.

## Обзор workflow

Файл `.github/workflows/ci.yml` запускается при `push` в `master` и ветки
`ci/**`, при `pull_request` и вручную через `workflow_dispatch`.

| Job | Что делает |
| --- | --- |
| `shell-tests` | Запускает регрессионные тесты `scripts/ci/*.sh` на временных фикстурах. |
| `detect` | Определяет наличие .NET-проектов и frontend-пакетов, публикует Summary. |
| `backend` | Выполняет `restore`, сборку `Release`, проверку форматирования и тесты .NET; при наличии тестовых проектов собирает покрытие. |
| `frontend` | Устанавливает зависимости и запускает объявленные в `package.json` проверки. |
| `sql-lint` | Ставит SQLFluff на Python 3.12 и проверяет все отслеживаемые Git файлы `*.sql`. |

Все действия закреплены по SHA. У job нет прав на запись в репозиторий, а
существующие артефакты логов и проверки безопасности сохранены.

## SQLFluff

### Конфигурация и правила

Настройки лежат в корневом `.sqlfluff` и совпадают с эталонными:

| Правило | Значение | Смысл |
| --- | --- | --- |
| `dialect` | `postgres` | Диалект SQL. |
| `max_line_length` | `100` | Максимальная длина строки. |
| `tab_space_size`, `indent_unit` | `2`, `space` | Отступ в два пробела. |
| `references.consistent` | `single_table_references = unqualified` | Для запросов с одной таблицей ссылки на столбцы не квалифицируются именем таблицы. |
| `references.keywords` | `ignore_words = data, body, name` | Слова `data`, `body`, `name` не считаются зарезервированными ключевыми словами. |
| `capitalisation.functions` | `extended_capitalisation_policy = lower` | Имена функций пишутся в нижнем регистре. |

Версия SQLFluff зафиксирована в `requirements-sqlfluff.txt` (`sqlfluff==4.6.1`).

### Локальная установка и запуск

Нужен Python. В CI используется Python 3.12.

```bash
python -m venv .venv
source .venv/bin/activate          # Linux / macOS
# source .venv/Scripts/activate    # Windows Git Bash
python -m pip install -r requirements-sqlfluff.txt
```

Проверить все отслеживаемые файлы так же, как в CI:

```bash
bash scripts/ci/sql-lint.sh
```

Проверить отдельный файл или исправить замечания:

```bash
python -m sqlfluff lint path/to/query.sql
python -m sqlfluff fix path/to/query.sql
```

`scripts/ci/sql-lint.sh` получает список файлов через `git ls-files -z -- '*.sql'`
и передаёт пути отдельными экранированными аргументами. Поэтому:

- проверяются только файлы из Git-индекса; новый файл нужно предварительно
  добавить через `git add`;
- пробелы, кавычки, `$`, `;` и другие спецсимволы в путях не ломают вызов и не
  исполняются shell;
- если отслеживаемых `.sql` файлов нет, скрипт не падает: пишет сообщение о
  пропуске в лог job и в GitHub Actions Summary.

Фиктивные SQL-файлы в репозиторий не добавляются. Job `sql-lint` использует
`actions/setup-python`, устанавливает зависимости из
`requirements-sqlfluff.txt` и запускает тот же скрипт.

## Покрытие .NET

### Текущее состояние

В репозитории есть production-проект `Back-end/Back-end.csproj`, но нет тестовых
проектов (нет `Microsoft.NET.Test.Sdk` и `<IsTestProject>true</IsTestProject>`).
Поэтому backend сообщает `Tests: Not Configured` и
`Coverage: Not Configured`, а Summary выводит:

```text
Coverage: Not Configured — .NET test projects not found.
```

Отсутствие тестов никогда не показывается как покрытие 0%. Минимальный порог
покрытия намеренно не задан.

### Как добавить тестовый проект с покрытием

Тестовым считается `.csproj`, содержащий ссылку на `Microsoft.NET.Test.Sdk` или
свойство `<IsTestProject>true</IsTestProject>`. Для сбора покрытия через Coverlet
в тестовый проект нужно добавить `coverlet.collector`:

```xml
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <IsTestProject>true</IsTestProject>
    <IsPackable>false</IsPackable>
  </PropertyGroup>

  <ItemGroup>
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="..." />
    <PackageReference Include="xunit" Version="..." />
    <PackageReference Include="xunit.runner.visualstudio" Version="..." />
    <PackageReference Include="coverlet.collector" Version="...">
      <PrivateAssets>all</PrivateAssets>
      <IncludeAssets>runtime; build; native; contentfiles; analyzers; buildtransitive</IncludeAssets>
    </PackageReference>
  </ItemGroup>
</Project>
```

Версии пакетов выбираются актуальные; важно, чтобы `coverlet.collector` был именно
в тестовом проекте. Добавлять его в `Back-end/Back-end.csproj` не нужно.

Тестовый проект следует добавить в решение, чтобы он участвовал в общем
`restore`, сборке `Release` и `dotnet format`:

```bash
dotnet sln CourseProject2_SmartCookbook.slnx add Back-end.Tests/Back-end.Tests.csproj
```

При отсутствии `.sln`/`.slnx` backend сам обнаруживает `.csproj`-файлы.

### Как backend собирает покрытие

`scripts/ci/backend.sh` для каждого найденного тестового проекта:

1. Запускает `dotnet test <project> --configuration Release --verbosity normal
   --collect:"XPlat Code Coverage" --results-directory <отдельный каталог>`.
   Каждый проект пишет Cobertura XML в собственный каталог
   `TestResults/<номер>-<имя-проекта>`, поэтому файлы с одинаковыми именами не
   перезаписывают друг друга.
2. Проверяет, что `dotnet test` создал хотя бы один `*.cobertura.xml`. Если
   Coverlet не запустился (например, забыт `coverlet.collector`), фиксируется
   `Coverage: Failed`.
3. Выполняет `dotnet tool restore` и `dotnet tool run reportgenerator` с версией
   ReportGenerator, закреплённой в `.config/dotnet-tools.json`. Ошибка restore или
   ReportGenerator после успешных тестов делает job красным.
4. Объединяет отчёты и записывает в каталог покрытия:
   - `report/index.html` — HTML-отчёт;
   - `report/Cobertura.xml` — объединённый Cobertura XML;
   - `report/Summary.txt` — текстовую сводку ReportGenerator;
   - `coverage-summary.md` — краткую сводку для GitHub Actions Summary;
   - `TestResults/...` — исходные отчёты Coverlet по проектам.

Строки и ветви считаются по объединённому `Cobertura.xml`; в Summary job
выводятся проценты и счётчики (`покрыто/всего`). ReportGenerator запускается
только при наличии тестовых проектов и результатов тестов.

### Локальный запуск

Из Git Bash или Linux/macOS:

```bash
export AUDIT_LOG_DIR=/tmp/smartcookbook-audit/backend
export AUDIT_RESULTS_FILE=/tmp/smartcookbook-audit/backend-results.tsv
export AUDIT_COVERAGE_DIR=/tmp/smartcookbook-audit/backend-coverage
bash scripts/ci/backend.sh
```

После запуска отчёт открывается по пути
`/tmp/smartcookbook-audit/backend-coverage/report/index.html` (в Windows Git Bash
`/tmp` соответствует временному каталогу пользователя). Логи шагов лежат в
`/tmp/smartcookbook-audit/backend/`.

Если тестовых проектов нет, скрипт завершится успешно, создаст только пустые
служебные каталоги и запишет `Coverage: Not Configured`; отчёт не формируется.

### Где скачать артефакты в GitHub Actions

1. Откройте нужный запуск во вкладке **Actions**.
2. В разделе **Artifacts** скачайте:
   - `backend-coverage` — HTML-отчёт, объединённый Cobertura, текстовую сводку и
     исходные результаты Coverlet. Если покрытие не формировалось, артефакт не
     создаётся (`if-no-files-found: ignore`);
   - `backend-check-logs` — логи restore/build/format/тестов и генерации покрытия.
3. Распакуйте архив `backend-coverage` и откройте `report/index.html` в браузере.
   Артефакты хранятся 14 дней.

Итоговая сводка job доступна на странице запуска: таблица проверок, проценты
покрытия строк и ветвей со счётчиками и указание на артефакт
`backend-coverage`.

## Регрессионные тесты скриптов

```bash
bash scripts/ci/tests/run-tests.sh
```

Тесты работают на временных Git-фикстурах и подменённых `dotnet`/`npm`/`yarn`/
`pnpm`/`sqlfluff`, не требуют сети и не изменяют реальный репозиторий. Они
проверяют обнаружение стеков, SQLFluff-обнаружение и пропуск без SQL, генерацию
Cobertura/HTML, несколько тестовых проектов, отсутствие тестов и ошибки
ReportGenerator.
