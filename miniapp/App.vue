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
.care-page view { box-sizing: border-box; }
.care-header { position: sticky; top: 0; z-index: 6; background: var(--care-brand); color: white; }
.care-message { padding: 32px var(--care-gutter); text-align: center; font-size: 13px; color: var(--care-muted); }
/* #endif */
</style>
