<script setup>
import { onLaunch, onShow } from '@dcloudio/uni-app'
import { checkAppAccess } from '@/utils/app-access.js'
import { noteEntry, retryEntryReports, retryRevocations } from '@/store/session.js'

onLaunch(() => {
  uni.onNetworkStatusChange(({ isConnected }) => {
    if (isConnected) {
      retryRevocations()
      retryEntryReports()
    }
  })
})

onShow(options => {
  retryRevocations()
  checkAppAccess()
  noteEntry(options)
})
</script>

<style lang="scss">
page {
  background-color: #fff;
  font-size: $uni-font-size-base;
  --appearance-accent: #5276bf;
  --appearance-action: #5076c1;
  --appearance-tint: #dce6f8;
  --appearance-surface: #f3f3f5;
  --appearance-background: linear-gradient(180deg, #a3bdf0, #f3f3f5 78%);
  --appearance-radius: 20rpx;
}
.appearance-c {
  --appearance-accent: #786438;
  --appearance-action: #887340;
  --appearance-tint: #e9e0c8;
  --appearance-surface: #f5f4f2;
  --appearance-background: linear-gradient(180deg, #cec4a4, #f5f4f2 78%);
}
@import "./pages/care.scss";
/* #ifdef PEIZHEN_PREVIEW */
@import "./pages/staff/work.scss";
/* #endif */

.care-page, .care-login {
  --care-brand: #155746;
  --care-accent: #258365;
  --care-gold: #{$care-gold};
  --care-background: #{$care-background};
  --care-tint: #e8f2ec;
  --care-text: #1f332a;
  --care-muted: #5c7266;
  --care-link: #126349;
  --care-price: #b95020;
  --care-border: #e2ebe5;
  --care-card: #fff;
  --care-shadow: #{$care-card-shadow};
  --care-radius: #{$care-card-radius};
  --care-button-radius: 999px;
  --care-gutter: #{$care-gutter};
  --care-font: #{$care-font-base};
  --care-action: linear-gradient(135deg, var(--care-accent), var(--care-brand));
  --care-hero: linear-gradient(180deg, var(--care-brand) 0, #104d40 58%, #1d6b53 100%);
  --care-rail: linear-gradient(180deg, var(--care-accent) 0, var(--care-brand) 9px, #104d40 100%);
  --care-cta: linear-gradient(180deg, var(--care-accent), #104d40);
  --care-cta-shadow: inset 0 1px 0 rgba(255,230,180,.36), 0 3px 8px rgba(16,77,64,.22);
}
.care-page {
  min-height: 100vh;
  background: var(--care-background);
  color: var(--care-text);
  font-family: -apple-system, "PingFang SC", sans-serif;
  font-size: var(--care-font);
  line-height: 1.4;
}
.care-second {
  --care-brand: #ce500e;
  --care-accent: #ef792b;
  --care-action: #bf4509;
  --care-hero: linear-gradient(180deg, #d85c16, #c84b0b);
  --care-rail: linear-gradient(180deg, var(--care-accent) 0, var(--care-brand) 9px, var(--care-action) 100%);
  --care-cta: linear-gradient(180deg, #c84b0b, #ad390a);
  --care-cta-shadow: inset 0 1px 0 rgba(255,214,168,.52), 0 3px 8px rgba(173,57,10,.22);
  --care-background: #f8f6f3;
  --care-text: #302e2b;
  --care-muted: #726f6b;
  --care-price: #c0440a;
  --care-link: #ad390a;
  --care-gold: #ed702e;
  --care-border: #f1ebe4;
  --care-radius: 12rpx;
  --care-button-radius: 9rpx;
  --care-shadow: none;
  --care-gutter: 20rpx;
  --care-tint: #fff1e5;
  --care-status-action: var(--care-action);
  --care-status-illustration: hue-rotate(230deg) saturate(1.3);
  --care-status-ink: var(--care-text);
  --care-status-muted: var(--care-muted);
}
.care-second .care-header { background:white; color:var(--care-text); }
.care-second .bc-title { border:0; padding-left:0; color:var(--care-text); }
.care-second .bc-line { color:var(--care-link); border-color:#f3bd9e; }
.care-second .bc-row { color:var(--care-text); border-color:var(--care-border); }
.care-second .bc-row input, .care-second .bc-input { color:var(--care-text); }
.care-second .bc-chip { background:var(--care-background); color:var(--care-text); }
.care-second .bc-on { background:var(--care-tint); color:var(--care-link); box-shadow:inset 0 0 0 1px var(--care-accent); }
.care-second .bc-hero .bc-sub, .care-second .bc-hero .ledger text { color:#fff; }
.care-second .bc-note { color:var(--care-muted); }
.care-second .bc-default-avatar, .care-second .bc-empty-photo { background:var(--care-tint); color:var(--care-link); }
.care-page view { box-sizing: border-box; }
.care-header { position: sticky; top: 0; z-index: 6; background: var(--care-brand); color: white; }
.care-empty-screen { display:flex; flex-direction:column; box-sizing:border-box; min-height:100vh; }
/* 高度由页面提供，筛选、底栏占位与操作区按实际内容排版。 */
.care-empty-panel, .care-empty-slot { display:flex; flex-direction:column; flex:1 0 auto; min-width:0; }
/* 主区单独显示状态时没有固定操作栏，覆盖页面为表单按钮预留的空间。 */
.care-empty-screen.care-safe-end { padding-bottom:env(safe-area-inset-bottom) !important; }
.care-empty-panel { margin:var(--care-gutter); }
.care-empty-panel, .care-empty-surface {
  background:var(--care-card, #fff);
  border-radius:var(--care-radius);
  box-shadow:var(--care-shadow);
}
.care-message { padding: 32px var(--care-gutter); text-align: center; font-size: 13px; color: var(--care-muted); }
@import "./pages/care-third.scss";
</style>
