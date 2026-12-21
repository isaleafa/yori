# 如何给 Yori 编写自己的 DIY 工具插件

每个人想塞进个人工作台的小工具都不一样——有人想看家庭 NAS 温度和电费，有人想查公司班车、课表、排班或触发 Home Assistant 场景。

Yori 没有引入复杂的动态链接库或微前端框架，而是采用了一套**极简、强类型、前后端一致的声明式注册约定**：新增一个专属工具只需要 **1 个 Go 文件 + 1 个 Vue 文件 + 1 行注册**。

---

## 架构概览

```text
Go 后端 (tools_registry.go)                  Web 前端 (web/src/tools/registry.ts)
┌───────────────────────────┐                ┌─────────────────────────────────┐
│ type ToolModule interface │                │ export const TOOL_REGISTRY = [  │
│   Meta(s *service)        │── /api/config ─▶   { id, label, component },     │
│   RegisterRoutes(mux, s)  │   (下发启用清单) │ ]                               │
└───────────────────────────┘                └─────────────────────────────────┘
         ▲                                                   ▲
   init() 自动注册                                     defineAsyncComponent
   tool_quick_actions.go                              ToolsQuickActions.vue
```

所有工具遵循两条原则：
1. **自动发现与按需隐藏**：后端 `Meta(s *service)` 返回 `Enabled: false`（例如未配置对应 Token）时，该工具会自动在前端隐藏，不留死按钮。
2. **代码按需分包**：前端每个工具都通过 `defineAsyncComponent` 懒加载，不影响首屏加载速度。

---

## 实战：3 步新增一个工具（以内置 `quick_actions` 为例）

你可以直接对照仓库里的参考实现：[tool_quick_actions.go](../tool_quick_actions.go) 和 [ToolsQuickActions.vue](../web/src/components/tools/ToolsQuickActions.vue)。

### 第 1 步：写后端模块（Go）

在仓库根目录新建 `tool_weather.go`（名字随意，建议统一 `tool_*.go` 前缀）：

```go
package main

import "net/http"

type weatherTool struct{}

func init() {
	registerTool(weatherTool{})
}

func (weatherTool) Meta(s *service) ToolMeta {
	return ToolMeta{
		ID:          "weather",
		Name:        "通勤天气",
		Description: "实时查看家与公司的天气与降雨提醒",
		Category:    "custom",
		Enabled:     true, // 也可以按环境变量决定是否启用
	}
}

func (weatherTool) RegisterRoutes(mux *http.ServeMux, s *service) {
	mux.HandleFunc("GET /api/tools/weather", func(w http.ResponseWriter, r *http.Request) {
		if !s.isAdmin(r) {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"city": "上海",
			"temp": "18°C",
			"desc": "多云转晴",
		})
	})
}
```

> **安全提醒**：每个自定义接口开头务必加上 `if !s.isAdmin(r) { w.WriteHeader(http.StatusUnauthorized); return }`，即可自动复用 Yori 的 Cookie/Bearer 鉴权和 Origin 防护。

### 第 2 步：写前端组件（Vue 3）

在 `web/src/components/tools/` 下新建 `ToolsWeather.vue`：

```vue
<script setup lang="ts">
import { onMounted, ref } from 'vue'

const emit = defineEmits<{
  toast: [message: string]
  unauthorized: []
}>()

const data = ref<{ city: string; temp: string; desc: string } | null>(null)

async function load() {
  const res = await fetch('/api/tools/weather', { credentials: 'same-origin' })
  if (res.status === 401) { emit('unauthorized'); return }
  data.value = await res.json()
}

onMounted(() => void load())
defineExpose({ reload: load }) // 接入全局刷新按钮与 R 快捷键
</script>

<template>
  <div class="tools-panel">
    <section class="tools-card">
      <header class="tools-card-head">
        <div class="tools-card-title">
          <div>
            <h2>通勤天气</h2>
            <p class="tools-sub">DIY 工具示例</p>
          </div>
        </div>
        <button type="button" class="tools-mini-btn" @click="load">刷新</button>
      </header>
      <p v-if="data">{{ data.city }} · {{ data.temp }} · {{ data.desc }}</p>
    </section>
  </div>
</template>
```

直接复用内置 CSS 类名（`tools-panel` / `tools-card` / `tools-card-head` / `tools-list` / `tools-row-card`），你的工具会自动获得和系统完全一致的**明暗双主题 + 桌面多列网格 + 手机自适应样式**。

### 第 3 步：在注册表登记 1 行

打开 `web/src/tools/registry.ts`，在 `TOOL_REGISTRY` 数组追加一项（`id` 与后端 `ToolMeta.ID` 一致）：

```ts
{
  id: 'weather',
  label: '通勤天气',
  description: '实时查看家与公司的天气与降雨提醒',
  category: 'custom',
  component: defineAsyncComponent(() => import('../components/tools/ToolsWeather.vue')),
}
```

保存后运行 `cd web && npm run build && cd .. && DEMO_MODE=1 go run .`，左侧边栏和工具页里就会自动出现你的新工具。

---

## 进阶：如何优雅地隔离“私人工具”与“开源代码”？

如果你像作者一样，既想把 Yori 开源分享给别人，又想在自己部署的二进制里带入公司排班、校园系统、内部账单等**不能公开的私人工具**，推荐使用 Go 的 **Build Tags**：

1. 把你的私人工具文件放进被 `.gitignore` 忽略的文件名模式（例如 `private_tool_*.go`），并在文件第一行加上：
   ```go
   //go:build private
   ```
2. 开源版普通编译时：
   ```bash
   go build -o yori .
   ```
   不会包含任何私人代码。
3. 你自己部署编译时加上 `-tags private`：
   ```bash
   go build -tags private -o yori .
   ```
   所有私人工具会在 `init()` 自动注册并随 `/api/config` 呈现，开源主干永远干干净净，两边升级零冲突。
