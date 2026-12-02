/** 路由参数：进入某个会话 */
export interface ChatParam {
  id: string;
  title: string;
  model?: string;
  effort?: string;
}

/** 路由参数：进入开发者工单详情 */
export interface DeskDetailParam {
  kind: string; // 'gh' | 'cf'
  issueNum: number;
  cfId: string;
  title: string;
}
