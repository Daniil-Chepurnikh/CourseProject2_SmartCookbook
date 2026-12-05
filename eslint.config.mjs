// Единая ESLint-конфигурация для всего репозитория (плоский формат, ESLint 9/10).
// Действует и на скрипты статических сайтов Contacts/ и FAQ/, включая JS внутри <script> в HTML.
// Форматирование здесь сознательно отключено — за него отвечает Prettier (см. eslint-config-prettier в конце).
import js from "@eslint/js";
import globals from "globals";
import html from "eslint-plugin-html";
import prettier from "eslint-config-prettier/flat";

export default [
  {
    // Артефакты сборки и сторонний код: линить нечего и незачем.
    ignores: [
      "**/node_modules/**",
      "**/bin/**",
      "**/obj/**",
      "**/out/**",
      "**/publish/**",
      "**/.vs/**",
      "vendor/**",
      "lib/**",
      "**/*.min.js",
    ],
  },

  js.configs.recommended,

  {
    // Клиентский код статических сайтов: отдельные .js-файлы и инлайновые <script>.
    files: ["**/*.js", "**/*.mjs", "**/*.cjs", "**/*.html"],
    plugins: { html },
    languageOptions: {
      ecmaVersion: "latest",
      sourceType: "module",
      globals: {
        ...globals.browser,
      },
    },
    linterOptions: {
      reportUnusedDisableDirectives: "error",
    },
    rules: {
      // Только правила, связанные с корректностью; спорные стилевые правила намеренно не включены.
      eqeqeq: ["error", "smart"],
      "no-var": "error",
      "prefer-const": "error",
      curly: ["error", "multi-line"],
      "object-shorthand": "error",
      "no-unused-vars": ["error", { argsIgnorePattern: "^_", varsIgnorePattern: "^_" }],
    },
  },

  // Node-скрипты обслуживания репозитория (если появятся в корне).
  {
    files: ["scripts/**/*.js", "scripts/**/*.mjs", "*.config.js", "*.config.mjs"],
    languageOptions: {
      ecmaVersion: "latest",
      sourceType: "module",
      globals: {
        ...globals.node,
      },
    },
  },

  // Отключает все stylistic-правила ESLint, конфликтующие с Prettier. Должно быть последним.
  prettier,
];
