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
/* #ifdef PEIZHEN_PREVIEW */
@import "./pages/care.scss";
@import "./pages/staff/work.scss";
/* #endif */

.care-page, .care-login {
  --care-brand: #{$care-brand};
  --care-accent: #{$care-accent};
  --care-gold: #{$care-gold};
  --care-background: #{$care-background};
  --care-text: #1f332a;
  --care-muted: #5c7266;
  --care-link: #18775a;
  --care-price: #b95020;
  --care-border: #e2ebe5;
  --care-card: #fff;
  --care-shadow: #{$care-card-shadow};
  --care-radius: #{$care-card-radius};
  --care-gutter: #{$care-gutter};
  --care-font: #{$care-font-base};
  --care-action: linear-gradient(135deg, var(--care-accent), var(--care-brand));
  --care-hero: linear-gradient(150deg, var(--care-brand), #164d3d 45%, var(--care-accent));
}
.care-page {
  min-height: 100vh;
  background: var(--care-background);
  color: var(--care-text);
  font-family: -apple-system, "PingFang SC", sans-serif;
  font-size: var(--care-font);
  line-height: 1.4;
}
/* #ifdef PEIZHEN_PREVIEW */
.care-second {
  --care-brand: #ed702e;
  --care-accent: #ef833c;
  --care-action: #e96322;
  --care-hero: linear-gradient(#ef853c,#ec682b);
  --care-background: #f5f5f5;
  --care-text: #302e2b;
  --care-muted: #726f6b;
  --care-price: #d95218;
  --care-link: #b64b16;
  --care-gold: #ed702e;
  --care-border: #f1efeb;
  --care-radius: 12rpx;
  --care-shadow: none;
  --care-gutter: 20rpx;
  --care-tint: #fff5e9;
  --care-status-action: var(--care-action);
  --care-status-illustration: hue-rotate(230deg) saturate(1.3);
  --care-status-ink: var(--care-text);
  --care-status-muted: var(--care-muted);
}
.care-second .care-header { background:white; color:var(--care-text); }
.care-second .bc-title { border:0; padding-left:0; color:var(--care-text); }
.care-second .bc-primary, .care-second .bc-line, .care-second .bc-chip { border-radius:9rpx; }
.care-second .bc-line { color:var(--care-link); border-color:#f3bd9e; }
.care-second .bc-row { color:var(--care-text); border-color:var(--care-border); }
.care-second .bc-row input, .care-second .bc-input { color:var(--care-text); }
.care-second .bc-chip { background:var(--care-background); color:var(--care-text); }
.care-second .bc-on { background:var(--care-tint); color:var(--care-link); box-shadow:inset 0 0 0 1px #efac7c; }
.care-second .bc-note { color:var(--care-muted); }
.care-second .bc-default-avatar, .care-second .bc-empty-photo { background:var(--care-tint); color:var(--care-link); }
/* #endif */
.care-page view { box-sizing: border-box; }
.care-header { position: sticky; top: 0; z-index: 6; background: var(--care-brand); color: white; }
/* #ifdef PEIZHEN_PREVIEW */
.care-message { padding: 32px var(--care-gutter); text-align: center; font-size: 13px; color: var(--care-muted); }
/* #endif */
</style>
