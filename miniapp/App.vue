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
.care-page { min-height: 100vh; background: #f2f8f4; color: #1f332a; font-family: -apple-system, "PingFang SC", sans-serif; font-size: 16px; line-height: 1.4; }
.care-page view { box-sizing: border-box; }
.care-header { position: sticky; top: 0; z-index: 6; background: #1a5a47; color: white; }
.care-message { padding: 32px 12px; text-align: center; font-size: 13px; color: #5c7266; }
/* #endif */
</style>
