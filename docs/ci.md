# CI и локальные проверки

Документ описывает SQLFluff-линтинг и сбор покрытия .NET и Frontend в CI
SmartCookbook, правила конфигурации и способы повторить проверки локально.

## Обзор workflow

Файл `.github/workflows/ci.yml` запускается при `push` в `master` и ветки
`ci/**`, при `pull_request` и вручную через `workflow_dispatch`.

| Job | Что делает |
| --- | --- |
| `shell-tests` | Запускает регрессионные тесты `scripts/ci/*.sh` на временных фикстурах. |
| `detect` | Определяет наличие .NET-проектов и frontend-пакетов, публикует Summary. |
| `backend` | Выполняет `restore`, сборку `Release`, проверку форматирования и тесты .NET; при наличии тестовых проектов собирает покрытие. |
| `frontend` | Устанавливает зависимости и запускает объявленные в `package.json` проверки; при наличии `test:coverage` собирает покрытие Frontend. |
| `sql-lint` | Ставит SQLFluff на Python 3.12, выполняет интеграционный тест настоящего SQLFluff и проверяет все отслеживаемые Git файлы `*.sql`. |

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
`requirements-sqlfluff.txt`, затем запускает интеграционный тест
`scripts/ci/tests/sqlfluff-integration.sh` и только после него — `sql-lint.sh`.

### Интеграционный тест установленного SQLFluff

`scripts/ci/tests/sqlfluff-integration.sh` проверяет реально установленный
SQLFluff (без подмены из регрессионных тестов) с корневым `.sqlfluff`:

1. Сверяет версию установленного `sqlfluff --version` с версией, закреплённой в
   `requirements-sqlfluff.txt`.
2. Создаёт временные файлы вне репозитория (`mktemp -d`) и удаляет их через
   `trap` при любом завершении.
3. Убеждается, что валидный PostgreSQL-запрос `SELECT 1;` принимается с
   конфигурацией `.sqlfluff` из корня репозитория.
4. Убеждается, что синтаксически неверный `SELEC 1;` возвращает ненулевой код
   и что причина — ошибка разбора SQL, а не сбой установки.
5. Пишет результат в GitHub Actions Summary. Тест выполняется всегда, даже
   если в репозитории нет отслеживаемых `.sql` файлов; `sql-lint.sh` при их
   отсутствии по-прежнему сообщает `Skipped`.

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

### Безопасность каталога покрытия Backend

`scripts/ci/backend.sh` перед очисткой проверяет `AUDIT_COVERAGE_DIR` (по
умолчанию `$AUDIT_LOG_DIR/coverage`) и отказывается работать, если путь:

- пустой или указывает на символическую ссылку;
- является корнем файловой системы, корнем репозитория, домашним каталогом или
  родительским каталогом репозитория;
- находится внутри `.git` или внутри репозитория вне `.audit` (локальный
  сценарий `scripts/audit.sh` использует `<repo>/.audit`, поэтому он разрешён);
- содержит символические ссылки или не-каталоги на месте известных выходов
  `TestResults`, `report`, `coverage-summary.md`.

Каталог считается принадлежащим CI только если внутри него находится обычный
файл-маркер `.smartcookbook-ci-output`, содержимое которого совпадает с
каноническим физическим путём каталога. Маркер привязан к конкретному каталогу:
устаревший или подменённый маркер, а также маркер-симлинк или каталог с его
именем не могут легитимизировать чужую директорию. Удаляются только известные
выходы (`TestResults`, `report`, `coverage-summary.md`). Посторонние файлы в
пользовательском каталоге не удаляются, а устаревшие результаты прошлого
запуска очищаются до запуска тестов. Служебный маркер не попадает в
публикуемый артефакт `backend-coverage` (`include-hidden-files: false`).
CI использует отдельный каталог `/tmp/smartcookbook-audit/backend-coverage`.

### Безопасность каталогов покрытия Frontend

`scripts/ci/frontend.sh` применяет те же принципы владения к каталогам
покрытия Frontend:

- Каталог `coverage/` проекта перед запуском `test:coverage` удаляется только
  если он принадлежит CI: внутри есть обычный файл-маркер
  `.smartcookbook-ci-output` с каноническим путём именно этого каталога, а все
  элементы каталога — известные артефакты HTML-отчёта (`index.html`,
  `coverage-summary.json`, `lcov.info`, ассеты HTML-отчёта и вложенные
  `.html`-страницы в подкаталогах) или сам маркер. Маркер-симлинк, каталог с
  именем маркера, подменённое содержимое маркера, неизвестные файлы и каталоги,
  любые симлинки и висячие ссылки приводят к отказу от очистки с диагностикой;
  данные при отказе сохраняются полностью.
- Каталог `coverage/` без маркера никогда не считается собственностью CI, даже
  если в нём лежат только знакомые файлы отчёта (`index.html`,
  `coverage-summary.json`). Такой каталог не удаляется и не переиспользуется:
  проверка завершается ошибкой, а пользовательские данные остаются на месте.
- Сервисный каталог `AUDIT_FRONTEND_COVERAGE_DIR` и вложенный `projects/` тоже
  помечаются маркером владения. При повторном запуске из `projects/` удаляются
  только каталоги `project-*`, которые либо имеют валидный маркер и содержат
  исключительно известные артефакты отчёта, либо без маркера содержат полный
  известный отчёт (`index.html` + `coverage-summary.json` и только известные
  файлы). Каталог `project-*` с пользовательскими или неизвестными файлами,
  неполным отчётом, симлинком или без доказательства владения не удаляется:
  запуск останавливается с понятной диагностикой, все файлы сохраняются.
  Неизвестные записи верхнего уровня в `projects/` (не `project-*`), например
  пользовательский файл, сохраняются, и запуск продолжается.
- Ошибки создания или проверки маркера, а также ошибки удаления или копирования
  не подавляются: проверка покрытия получает `Failed`, а опасная очистка не
  продолжается.
- Символические ссылки в любом компоненте пути проверяются до создания
  каталогов, чтобы через них не могла быть записана пользовательская информация.
- Служебный маркер не копируется в каталог артефакта и не попадает в
  опубликованный `frontend-coverage` (в workflow дополнительно указано
  `include-hidden-files: false`).

В `.gitignore` добавлено правило `coverage/`, чтобы результаты Vitest и
прочих инструментов покрытия не попадали в репозиторий.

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

## Покрытие Frontend

### Контракт: скрипт `test:coverage`

Проект Frontend подключает сбор покрытия явно — объявляет скрипт
`test:coverage` в своём `package.json`:

```json
{
  "scripts": {
    "test:coverage": "vitest run --coverage"
  }
}
```

Правила `scripts/ci/frontend.sh`:

- если `test:coverage` объявлен, запускается только он; обычный `test` рядом с
  ним не выполняется;
- если `test:coverage` нет, но есть `test`, выполняется обычный `test`, а в
  результатах и Summary фиксируется
  `Coverage: Not Configured — package.json does not define test:coverage.`;
- если нет ни `test`, ни `test:coverage`, обе проверки получают
  `Not Configured` (тесты не запускаются, покрытие не формируется);
- если `test:coverage` завершился с ненулевым кодом, фиксируется
  `test:coverage: Failed` и `Coverage: Failed`, а job становится красным;
- если `test:coverage` завершился успешно, но не создал обязательные файлы
  покрытия, это тоже `Coverage: Failed` (а не `Passed` и не `0%`);
- скрипт не устанавливает зависимости в проект, где нет `test:coverage`, и не
  создаёт фиктивные отчёты.

Контракт не привязан к одному package manager: поддерживаются npm, Yarn Classic,
Yarn Modern (в том числе через Corepack) и pnpm; команда запускается тем же
менеджером, которым проект устанавливает зависимости.

### Рекомендуемая настройка Vitest

Для Vite-проектов рекомендуется Vitest с провайдером `v8`. Версия
`@vitest/coverage-v8` должна совпадать с версией `vitest` (например, обе
`4.1.12`):

```json
{
  "devDependencies": {
    "vitest": "4.1.12",
    "@vitest/coverage-v8": "4.1.12"
  },
  "scripts": {
    "test:coverage": "vitest run --coverage"
  }
}
```

```ts
// vitest.config.ts
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    coverage: {
      provider: "v8",
      reportsDirectory: "coverage",
      reporter: ["text", "text-summary", "html", "json-summary"],
    },
  },
});
```

`reportsDirectory: "coverage"` обязателен: скрипт читает отчёты именно из
`coverage/` в каталоге проекта.

### Файлы отчёта и каталог сбора

После успешного `test:coverage` обязательны:

- `coverage/index.html` — HTML-отчёт Vitest (открывается в браузере);
- `coverage/coverage-summary.json` — машиночитаемая сводка, из которой берутся
  проценты и счётчики строк и ветвлений.

Дополнительные файлы, которые создаёт HTML-репортёр Vitest (`*.html`, в том
числе вложенные страницы исходников, ассеты `base.css`, `block-navigation.js`,
`favicon.png`, `prettify.css`, `prettify.js`, `sort-arrow-sprite.png`,
`sorter.js`), а также `lcov.info` сохраняются, но не требуются. Проценты в
Summary берутся из `coverage-summary.json`; если ветвления в отчёте
отсутствуют, они показываются как `n/a` без счётчиков, а не как `0%`.

После проверки содержимого `coverage/` выбранные файлы и подкаталоги отчёта
копируются в отдельный каталог `AUDIT_FRONTEND_COVERAGE_DIR` (в CI —
`/tmp/smartcookbook-audit/frontend-coverage`), маркер владения исключается.
Затем временный `coverage/` проекта удаляется; ошибка копирования или удаления
делает проверку `Failed`. Для нескольких независимых Frontend-проектов каждый
получает собственную поддиректорию `projects/project-01/`,
`projects/project-02/` и т. п., поэтому отчёты не перезаписывают друг друга и
повторный запуск не перезаписывает существующий каталог артефакта.

### Где скачать артефакт `frontend-coverage`

1. Откройте запуск workflow во вкладке **Actions**.
2. В разделе **Artifacts** скачайте `frontend-coverage`. Отчёты сохраняются до
   завершения job и загружаются после выхода `frontend.sh`, поэтому удаление
   артефактов до upload не происходит. Если ни один проект не сформировал
   отчёт, скрипт безопасно удаляет только пустые служебные каталоги с
   маркерами, и артефакт не создаётся (`if-no-files-found: ignore`).
3. Распакуйте архив и откройте `projects/project-01/index.html` (или
   `project-02/index.html` для второго проекта) в браузере. В каталоге проекта
   также лежат `coverage-summary.json`, `lcov.info` (если создан), ассеты и
   вложенные HTML-страницы отчёта. Служебного маркера в артефакте нет.
4. Рядом доступен `frontend-check-logs` с логами install/lint/test и шагов
   покрытия.

В Summary job для каждого проекта выводятся имя (корень проекта), покрытие
строк и счётчики `покрыто/всего`, покрытие ветвлений и счётчики (если доступны),
а также имя артефакта `frontend-coverage`. Артефакты хранятся 14 дней.

### `Not Configured` и ошибки

`Coverage: Not Configured — package.json does not define test:coverage.` —
проект не подключил покрытие: скрипт `test:coverage` отсутствует в
`package.json`, отчёт не ожидался, job не падает.

`Coverage: Failed` — покрытие было настроено, но получить отчёт не удалось:
`test:coverage` упал, не создал `coverage/index.html` или
`coverage/coverage-summary.json`, JSON не разобрался, каталог
`AUDIT_FRONTEND_COVERAGE_DIR` небезопасен, не удалось создать/проверить маркер
владения, не удалось безопасно очистить устаревший `coverage/` (нет маркера,
неизвестные файлы, симлинк, висячая ссылка, отслеживаемые Git файлы) или
скопировать/удалить файлы отчёта. В этом случае job завершается с ненулевым
кодом, а Summary и лог объясняют причину; пользовательские файлы при отказе
сохраняются.

Если Frontend-проектов в репозитории нет (нет `package.json`), job `frontend`
пропускается через динамическое обнаружение в `detect`, а `frontend-coverage` не
создаётся.

## Регрессионные тесты скриптов

```bash
bash scripts/ci/tests/run-tests.sh
```

Тесты работают на временных Git-фикстурах и подменённых `dotnet`/`npm`/`yarn`/
`pnpm`/`sqlfluff`, не требуют сети и не изменяют реальный репозиторий. Они
проверяют обнаружение стеков, SQLFluff-обнаружение и пропуск без SQL, генерацию
Cobertura/HTML, несколько тестовых проектов, отсутствие тестов, ошибки
ReportGenerator, сценарии Frontend coverage (`test:coverage`, все
поддерживаемые package managers, HTML/JSON Summary, мультипроектные
поддиректории, ошибки и запись в Actions Summary), маркеры владения (валидный,
отсутствующий, подменённый, маркер-симлинк и каталог), сохранение пользовательских
и неизвестных файлов, обработку симлинков и висячих ссылок, отказы очистки,
исключение маркера из артефакта, сохранение отчётов до upload и безопасность
каталогов покрытия Backend. Настоящий SQLFluff дополнительно проверяется
интеграционным тестом `scripts/ci/tests/sqlfluff-integration.sh`.
