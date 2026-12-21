import { defineAsyncComponent, type Component } from 'vue'

export type BuiltinToolId = 'overview' | 'resets' | 'k40' | 'quick_actions' | 'cleaner'

export interface ToolRegistryItem {
  id: string
  label: string
  description: string
  category: 'system' | 'device' | 'utility' | 'custom'
  component?: Component
}

/**
 * Declarative Tool Registry for Yori Web.
 *
 * Adding a new DIY tool takes 2 steps on the frontend:
 * 1. Create your Vue component under `web/src/components/tools/ToolsMyTool.vue`.
 * 2. Append an entry to `TOOL_REGISTRY` below matching your Go `ToolModule` ID.
 *
 * Tools whose backend module reports `enabled: false` in `/api/config` are hidden automatically.
 */
export const TOOL_REGISTRY: ToolRegistryItem[] = [
  {
    id: 'overview',
    label: '总览',
    description: 'AdGuard DNS 防护、主机资源与关键服务状态',
    category: 'system',
  },
  {
    id: 'resets',
    label: '重置监控',
    description: 'AI Agent 额度重置窗口与公开故障追踪',
    category: 'system',
    component: defineAsyncComponent(() => import('../components/tools/ToolsAgentResets.vue')),
  },
  {
    id: 'k40',
    label: '备用机远控',
    description: '备用机电量、SmsForwarder 能力、WOL 与定时查询',
    category: 'device',
  },
  {
    id: 'quick_actions',
    label: '快捷动作 (DIY)',
    description: '自定义 Webhook 与脚本按钮示例（DIY 工具模板）',
    category: 'custom',
    component: defineAsyncComponent(() => import('../components/tools/ToolsQuickActions.vue')),
  },
  {
    id: 'cleaner',
    label: '一键洗图',
    description: '纯浏览器本地移除图片 EXIF/元数据',
    category: 'utility',
    component: defineAsyncComponent(() => import('../components/tools/ToolsImageCleaner.vue')),
  },
]
