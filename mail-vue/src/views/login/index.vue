<template>
  <div id="login-box" :style=" background ? 'background: var(--el-bg-color)' : ''" v-loading="oauthLoading" element-loading-text="登录中...">
    <div v-if="background" class="login-background" :style="background" aria-hidden="true"></div>
    <main class="login-card">
      <div class="login-brand">
        <img :src="brandLogo" alt="" />
        <span>{{ settingStore.settings.title }}</span>
      </div>
      <div class="container">
        <h1 class="form-title">{{ show === 'login' ? $t('mailSignInTitle') : $t('mailRegisterTitle') }}</h1>
        <p class="form-desc" v-if="show !== 'login'">{{ $t('regTitle') }}</p>
        <div v-show="show === 'login'">
          <label class="field-label" for="neutbo-login-email">{{ $t('emailAccount') }}</label>
          <el-input :class="!hideLoginDomain ? 'email-input' : ''" id="neutbo-login-email" v-model="form.email"
                    type="text" inputmode="email" autocomplete="username" @keyup.enter="submit">
            <template #append v-if="!hideLoginDomain">
              <div @click.stop="openSelect">
                <el-select
                    v-if="show === 'login'"
                    ref="mySelect"
                    v-model="suffix"
                    :placeholder="$t('select')"
                    class="select"
                >
                  <el-option
                      v-for="item in domainList"
                      :key="item"
                      :label="item"
                      :value="item"
                  />
                </el-select>
                <div style="color: var(--el-text-color-primary)">
                  <span>{{ suffix }}</span>
                  <Icon class="setting-icon" icon="mingcute:down-small-fill" width="20" height="20"/>
                </div>
              </div>
            </template>
          </el-input>
          <label class="field-label" for="neutbo-login-password">{{ $t('password') }}</label>
          <el-input id="neutbo-login-password" v-model="form.password" type="password" autocomplete="current-password" @keyup.enter="submit">
          </el-input>
          <div v-if="loginTurnstileShown" ref="loginTurnstileContainer"></div>
          <el-button class="btn" type="primary" @click="submit" :loading="loginLoading"
          >{{ $t('loginBtn') }}
          </el-button>
          <el-button v-for="p in oauthProviders" :key="p.key" class="btn" style="margin-top: 10px" @click="oauthLogin(p.key)">
            <el-avatar v-if="p.iconType === 'image'" :src="p.icon" :size="18" style="margin-right: 10px" />
            <Icon v-else :icon="p.icon" width="18" height="18" style="margin-right: 10px" />
            {{ p.label }}
          </el-button>
        </div>
        <div v-show="show !== 'login'">
          <el-input :class="!hideLoginDomain ? 'email-input' : ''" v-model="registerForm.email" type="text" :placeholder="$t('emailAccount')"
                    autocomplete="off" @keyup.enter="submitRegister">
            <template #append v-if="!hideLoginDomain">
              <div @click.stop="openSelect">
                <el-select
                    v-if="show !== 'login'"
                    ref="mySelect"
                    v-model="suffix"
                    :placeholder="$t('select')"
                    class="select"
                >
                  <el-option
                      v-for="item in domainList"
                      :key="item"
                      :label="item"
                      :value="item"
                  />
                </el-select>
                <div>
                  <span>{{ suffix }}</span>
                  <Icon class="setting-icon" icon="mingcute:down-small-fill" width="20" height="20"/>
                </div>
              </div>
            </template>
          </el-input>
          <el-input v-model="registerForm.password" :placeholder="$t('password')" type="password" autocomplete="off" @keyup.enter="submitRegister"/>
          <el-input v-model="registerForm.confirmPassword" :placeholder="$t('confirmPwd')" type="password"
                    autocomplete="off" @keyup.enter="submitRegister"/>
          <el-input v-if="settingStore.settings.regKey === 0" v-model="registerForm.code" :placeholder="$t('regKey')"
                    type="text" autocomplete="off" @keyup.enter="submitRegister"/>
          <el-input v-if="settingStore.settings.regKey === 2" v-model="registerForm.code"
                    :placeholder="$t('regKeyOptional')" type="text" autocomplete="off" @keyup.enter="submitRegister"/>
          <el-input v-model="verification.externalEmail" :placeholder="$t('externalEmailHint')" autocomplete="email"/>
          <el-input v-model="verification.emailVerificationCode" placeholder="6 位邮箱验证码" maxlength="6" inputmode="numeric">
            <template #append><el-button :disabled="sendCountdown > 0 || sendingCode" @click="sendCode">{{ sendCountdown ? `${sendCountdown} 秒后重发` : '发送验证码' }}</el-button></template>
          </el-input>
          <div v-show="verifyShow"
               ref="turnstileContainer"
               :key="turnstileContainerKey"
               class="register-turnstile"
               :data-sitekey="settingStore.settings.siteKey"
               data-callback="onTurnstileSuccess"
               data-error-callback="onTurnstileError"
               data-after-interactive-callback="loadAfter"
               data-before-interactive-callback="loadBefore"
          >
            <span style="font-size: 12px;color: #F56C6C" v-if="botJsError">{{ $t('verifyModuleFailed', {action: $t('regBtn')}) }}</span>
          </div>
          <el-button class="btn" style="margin: 0" type="primary" @click="submitRegister" :loading="registerLoading"
          >{{ $t('regBtn') }}
          </el-button>
          <el-button v-for="p in oauthProviders" :key="p.key" class="btn" style="margin-top: 10px" @click="oauthLogin(p.key)">
            <el-avatar v-if="p.iconType === 'image'" :src="p.icon" :size="18" style="margin-right: 10px" />
            <Icon v-else :icon="p.icon" width="18" height="18" style="margin-right: 10px" />
            {{ p.label }}
          </el-button>
        </div>
        <template v-if="settingStore.settings.register === 0">
          <div class="switch" v-if="show === 'login'">{{ $t('noAccount') }}
            <button type="button" @click="show = 'register'">{{ $t('regSwitch') }}</button></div>
          <div class="switch" v-else>{{ $t('hasAccount') }} <button type="button" @click="show = 'login'">{{ $t('loginSwitch') }}</button>
          </div>
        </template>
        <div class="public-info-links">
          <a href="/">关于 Neutbo Mail</a>
          <a href="/privacy">隐私政策</a>
        </div>
      </div>
    </main>
    <el-dialog class="neutbo-bind-dialog" v-model="showBindForm" title="注册邮箱" align-center @closed="resetBindTurnstile">
      <template #header="{ titleId, titleClass }">
        <div class="neutbo-dialog-brand"><img :src="brandLogo" alt="" /><span>Neutbo Mail</span></div>
        <h2 :id="titleId" :class="titleClass">创建你的邮箱</h2>
      </template>
      <div class="bind-container">
        <p class="neutbo-dialog-description">已为你建议邮箱地址，可以修改后继续。</p>
        <el-input :class="!hideLoginDomain ? 'email-input' : ''" v-model="bindForm.email" type="text" :placeholder="$t('emailAccount')" autocomplete="off" @keyup.enter="bind">
          <template #append v-if="!hideLoginDomain">
            <div @click.stop="openSelect">
              <el-select
                  ref="mySelect"
                  v-model="suffix"
                  :placeholder="$t('select')"
                  class="select"
              >
                <el-option
                    v-for="item in domainList"
                    :key="item"
                    :label="item"
                    :value="item"
                />
              </el-select>
              <div>
                <span>{{ suffix }}</span>
                <Icon class="setting-icon" icon="mingcute:down-small-fill" width="20" height="20"/>
              </div>
            </div>
          </template>
        </el-input>
        <el-input v-if="settingStore.settings.regKey === 0" v-model="bindForm.code" :placeholder="$t('regKey')"
                  type="text" autocomplete="off" @keyup.enter="bind"/>
        <el-input v-if="settingStore.settings.regKey === 2" v-model="bindForm.code"
                  :placeholder="$t('regKeyOptional')" type="text" autocomplete="off" @keyup.enter="bind"/>
        <p v-if="verifiedGoogleEmail" class="neutbo-verified-email">已使用 Google 验证邮箱<br><strong>{{ verifiedGoogleEmail }}</strong></p>
        <el-input v-if="!verifiedGoogleEmail" v-model="verification.externalEmail" :placeholder="$t('externalEmailHint')" autocomplete="email"/>
        <el-input v-if="!verifiedGoogleEmail" v-model="verification.emailVerificationCode" placeholder="6 位邮箱验证码" maxlength="6" inputmode="numeric">
          <template #append><el-button :disabled="sendCountdown > 0 || sendingCode" @click="sendCode">{{ sendCountdown ? `${sendCountdown} 秒后重发` : '发送验证码' }}</el-button></template>
        </el-input>
        <div v-if="bindTurnstileShown" ref="bindTurnstileContainer" class="bind-turnstile"></div>
        <el-button class="btn" type="primary" @click="bind" :loading="bindLoading"
        >创建并绑定
        </el-button>
      </div>
    </el-dialog>
  </div>
</template>

<script setup>
import router from "@/router";
import {computed, nextTick, onUnmounted, reactive, ref} from "vue";
import {login} from "@/request/login.js";
import {register} from "@/request/login.js";
import {sendRegistrationCode} from "@/request/login.js";
import {websiteConfig} from "@/request/setting.js";
import {isEmail} from "@/utils/verify-utils.js";
import {useSettingStore} from "@/store/setting.js";
import {useAccountStore} from "@/store/account.js";
import {useUserStore} from "@/store/user.js";
import {useUiStore} from "@/store/ui.js";
import {Icon} from "@iconify/vue";
import {cvtR2Url} from "@/utils/convert.js";
import {loginUserInfo} from "@/request/my.js";
import {permsToRouter} from "@/perm/perm.js";
import {useI18n} from "vue-i18n";
import {oauthBindUser, oauthLinuxDoLogin, oauthGithubLogin, oauthGoogleLogin} from "@/request/ouath.js";
import {reloadTurnstileScript} from "@/utils/turnstile-script.js";

const {t} = useI18n();
const accountStore = useAccountStore();
const userStore = useUserStore();
const uiStore = useUiStore();
const settingStore = useSettingStore();
const brandLogo = `${import.meta.env.BASE_URL}neutbo-bird-v1.svg`
const loginLoading = ref(false)
const bindLoading = ref(false)
const oauthLoading = ref(false);
const showBindForm = ref(false);
const verifiedGoogleEmail = ref('');
const show = ref('login')

const verification = reactive({externalEmail: '', emailVerificationCode: '', emailChallenge: ''})
const sendCountdown = ref(0)
const sendingCode = ref(false)
let countdownTimer
let sentEmail = ''
onUnmounted(() => clearInterval(countdownTimer))

async function sendCode() {
  const email = verification.externalEmail.trim().toLowerCase()
  if (!isEmail(email)) { ElMessage.error('请输入有效的外部邮箱'); return }
  sendingCode.value = true
  verification.emailChallenge = ''
  try {
    const data = await sendRegistrationCode(email)
    sentEmail = email
    verification.emailChallenge = data.challenge
    verification.emailVerificationCode = ''
    sendCountdown.value = 60
    clearInterval(countdownTimer)
    countdownTimer = setInterval(() => { if (--sendCountdown.value <= 0) clearInterval(countdownTimer) }, 1000)
    ElMessage.success('验证码已发送，请检查邮箱')
  } finally { sendingCode.value = false }
}

function verificationParams() {
  if (!verification.emailChallenge || verification.externalEmail.trim().toLowerCase() !== sentEmail || !/^\d{6}$/.test(verification.emailVerificationCode)) {
    ElMessage.error('请先获取并输入当前外部邮箱的6位验证码')
    return null
  }
  return { ...verification, externalEmail: sentEmail }
}

const oauthKeys = ['linuxdo', 'github', 'google']

const oauthProviders = computed(() => {
  const allProviders = [
    { key: 'google', label: 'Google', icon: 'devicon:google', iconType: 'iconify' },
    { key: 'github', label: 'GitHub', icon: 'codicon:github-inverted', iconType: 'iconify' },
    { key: 'linuxdo', label: 'LinuxDo', icon: '/image/linuxdo.webp', iconType: 'image' },
  ]
  return allProviders.filter(p => settingStore.settings[p.key + 'Switch'] === 0)
})

const bindForm = reactive({
  email: '',
  bindToken: '',
  code: ''
})

const form = reactive({
  email: '',
  password: '',

});
const mySelect = ref()
const suffix = ref('')
const registerForm = reactive({
  email: '',
  password: '',
  confirmPassword: '',
  code: null
})
const domainList = settingStore.domainList;
const registerLoading = ref(false)
suffix.value = domainList[0]
const verifyShow = ref(false)
const loginTurnstileShown = ref(false)
const loginTurnstileContainer = ref(null)
let loginTurnstileId = null
let loginTurnstileToken = ''
const bindTurnstileShown = ref(false)
const bindTurnstileContainer = ref(null)
let bindTurnstileId = null
let bindTurnstileToken = ''
let verifyToken = ''
let turnstileId = null
let botJsError = ref(false)
let verifyErrorCount = 0
let turnstileRecoveryAttempted = false
const turnstileContainer = ref(null)
const turnstileContainerKey = ref(0)

async function recoverTurnstile() {
  if (turnstileRecoveryAttempted) return
  turnstileRecoveryAttempted = true
  botJsError.value = false
  verifyToken = ''
  turnstileId = null
  turnstileContainerKey.value++
  try {
    const api = await reloadTurnstileScript()
    await nextTick()
    if (show.value === 'login' || !turnstileContainer.value) return
    turnstileId = api.render(turnstileContainer.value)
  } catch (error) {
    botJsError.value = true
    console.warn('Turnstile recovery failed', error)
  } finally {
    turnstileRecoveryAttempted = false
  }
}

window.onTurnstileSuccess = (token) => {
  verifyToken = token;
};

window.onTurnstileError = (e) => {
  if (verifyErrorCount >= 4) {
    return
  }
  verifyErrorCount++
  console.warn('人机验加载失败', e)
  setTimeout(() => {
    nextTick(() => {
      if (!turnstileId) {
        turnstileId = window.turnstile.render('.register-turnstile')
      } else {
        window.turnstile.reset(turnstileId);
      }
    })
  }, 1500)
};

window.loadAfter = (e) => {
  console.log('loadAfter')
}

window.loadBefore = (e) => {
  console.log('loadBefore')
}

const loginOpacity = computed(() => {
  const opacity = settingStore.settings.background ? settingStore.settings.loginOpacity ?? 1 : 1
  return `color-mix(in srgb, var(--el-bg-color) ${Math.min(100, Math.max(0, Number(opacity) * 100))}%, transparent)`
})

const hideLoginDomain = computed(() => settingStore.settings.loginDomain === 1)

const background = computed(() => {

  return settingStore.settings.background ? {
    'background-image': `url(${cvtR2Url(settingStore.settings.background)})`,
    'background-repeat': 'no-repeat',
    'background-size': 'cover',
    'background-position': 'center'
  } : ''
})

const openSelect = () => {
  mySelect.value.toggleMenu()
}

const getFullEmail = (email) => {
  return hideLoginDomain.value ? email : email + suffix.value
}

const getEmailName = (email) => {
  return email.split('@')[0]
}

async function oauthLogin(provider) {
  const clientId = settingStore.settings[provider + 'ClientId']
  const redirectUri = encodeURIComponent(window.location.origin + '/login')
  const state = Array.from(crypto.getRandomValues(new Uint8Array(32)), b => b.toString(16).padStart(2, '0')).join('')
  sessionStorage.setItem('oauthProvider', provider)
  sessionStorage.setItem('oauthState', state)
  let pkce = ''
  if (provider === 'google') {
    const verifier = Array.from(crypto.getRandomValues(new Uint8Array(32)), b => b.toString(16).padStart(2, '0')).join('')
    const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)))
    const challenge = btoa(String.fromCharCode(...digest)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
    sessionStorage.setItem('oauthPkceVerifier', verifier)
    pkce = `&code_challenge=${challenge}&code_challenge_method=S256`
  } else {
    sessionStorage.removeItem('oauthPkceVerifier')
  }
  const authorizeUrls = {
    linuxdo: `https://connect.linux.do/oauth2/authorize?client_id=${clientId}&redirect_uri=${redirectUri}&response_type=code&scope=openid+profile+email&state=${state}`,
    github: `https://github.com/login/oauth/authorize?client_id=${clientId}&redirect_uri=${redirectUri}&scope=user:email&state=${state}`,
    google: `https://accounts.google.com/o/oauth2/v2/auth?client_id=${clientId}&redirect_uri=${redirectUri}&response_type=code&scope=openid+profile+email&state=${state}${pkce}`,
  }
  window.location.href = authorizeUrls[provider]
}

const loginFns = {
  linuxdo: oauthLinuxDoLogin,
  github: oauthGithubLogin,
  google: oauthGoogleLogin,
}

oauthGetUser();

async function oauthGetUser() {

  const params = new URLSearchParams(window.location.search)
  const code = params.get('code')
  if (!code) return

  const provider = sessionStorage.getItem('oauthProvider')
  const expectedState = sessionStorage.getItem('oauthState')
  const codeVerifier = sessionStorage.getItem('oauthPkceVerifier')
  sessionStorage.removeItem('oauthProvider')
  sessionStorage.removeItem('oauthState')
  sessionStorage.removeItem('oauthPkceVerifier')
  window.history.replaceState({}, '', window.location.origin + window.location.pathname)
  if (!oauthKeys.includes(provider) || !expectedState || params.get('state') !== expectedState || (provider === 'google' && !codeVerifier)) {
    ElMessage.error('登录请求已失效，请重新登录')
    return
  }
  oauthLoading.value = true

  loginFns[provider](code, window.location.origin + '/login', codeVerifier).then(data => {

    if (!data.token) {
      if (!data.bindToken) throw new Error('Missing binding proof')
      bindForm.bindToken = data.bindToken
      verifiedGoogleEmail.value = provider === 'google' && typeof data.verifiedGoogleEmail === 'string' ? data.verifiedGoogleEmail : ''
      const source = String(data.userInfo?.username || '').split('@')[0].toLowerCase()
      const safe = source.replace(/[^a-z0-9._-]/g, '').replace(/^[._-]+|[._-]+$/g, '') || 'user'
      const random = Array.from(crypto.getRandomValues(new Uint8Array(3)), b => b.toString(16).padStart(2, '0')).join('')
      const min = Math.min(64, Number(settingStore.settings.minEmailPrefix) || 1)
      const alias = `${safe.slice(0, 57)}${random}`.padEnd(min, '0').slice(0, 64)
      bindForm.email = hideLoginDomain.value ? alias + suffix.value : alias
      showBindForm.value = true
      oauthLoading.value = false
      ElMessage({
        message: '请注册绑定一个邮箱',
        type: 'warning',
        duration: 4000,
        plain: true,
      })
      return;
    }

    saveToken(data.token);
  }).catch(() => {
    oauthLoading.value = false
  })
}

async function showBindTurnstile() {
  bindTurnstileShown.value = true
  await nextTick()
  try {
    const api = window.turnstile?.render ? window.turnstile : await reloadTurnstileScript()
    if (bindTurnstileId === null) {
      bindTurnstileId = api.render(bindTurnstileContainer.value, {
        sitekey: settingStore.settings.siteKey,
        callback: value => { bindTurnstileToken = value },
        'expired-callback': () => { bindTurnstileToken = '' },
        'error-callback': () => { bindTurnstileToken = ''; ElMessage.error('人机验证加载失败，请重试') }
      })
    }
  } catch {
    ElMessage.error('人机验证加载失败，请重试')
  }
}

function resetBindTurnstile() {
  if (bindTurnstileId !== null && window.turnstile?.remove) window.turnstile.remove(bindTurnstileId)
  bindTurnstileId = null
  bindTurnstileToken = ''
  bindTurnstileShown.value = false
}

async function bind() {

  if (bindLoading.value) return

  if (!bindForm.email) {
    ElMessage({
      message: t('emptyEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }


  if (getEmailName(bindForm.email).length < settingStore.settings.minEmailPrefix) {
    ElMessage({
      message: t('minEmailPrefix', {msg: settingStore.settings.minEmailPrefix}),
      type: 'error',
      plain: true,
    })
    return
  }

  let email = getFullEmail(bindForm.email);


  if (!isEmail(email)) {
    ElMessage({
      message: t('notEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (settingStore.settings.regKey === 0) {

    if (!bindForm.code) {

      ElMessage({
        message: t('emptyRegKeyMsg'),
        type: 'error',
        plain: true,
      })
      return
    }

  }

  const verify = verifiedGoogleEmail.value ? {} : verificationParams()
  if (!verify) return
  const needsTurnstile = settingStore.settings.registerVerify === 0 || (settingStore.settings.registerVerify === 2 && settingStore.settings.regVerifyOpen)
  if (needsTurnstile && !bindTurnstileToken) {
    bindLoading.value = true
    try {
      await showBindTurnstile()
      ElMessage.warning(t('botVerifyMsg'))
    } finally {
      bindLoading.value = false
    }
    return
  }
  const form = {email, bindToken: bindForm.bindToken, code: bindForm.code, token: bindTurnstileToken, ...verify}

  bindLoading.value = true
  oauthBindUser(form).then(data => {
    saveToken(data.token)
  }).catch(res => {
    bindLoading.value = false
    if (res.code === 400) {
      bindTurnstileToken = ''
      settingStore.settings.regVerifyOpen = true
      if (bindTurnstileId !== null) window.turnstile.reset(bindTurnstileId)
      else showBindTurnstile()
    }
  })
}

async function showLoginTurnstile() {
  loginTurnstileShown.value = true
  await nextTick()
  if (loginTurnstileId !== null) return
  try {
    const api = window.turnstile?.render ? window.turnstile : await reloadTurnstileScript()
    if (!loginTurnstileContainer.value) return
    loginTurnstileId = api.render(loginTurnstileContainer.value, {
      sitekey: settingStore.settings.siteKey,
      action: 'password_login',
      size: 'compact',
      callback: token => { loginTurnstileToken = token },
      'expired-callback': () => { loginTurnstileToken = '' },
      'error-callback': () => { loginTurnstileToken = '' }
    })
  } catch {
    ElMessage.error(t('verifyModuleFailed', {action: t('loginBtn')}))
  }
}

onUnmounted(() => {
  if (loginTurnstileId !== null) window.turnstile?.remove(loginTurnstileId)
  loginTurnstileId = null
})

const submit = async () => {
  if (loginLoading.value) return

  if (loginLoading.value) return

  if (!form.email) {
    ElMessage({
      message: t('emptyEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  let email = getFullEmail(form.email);

  if (!isEmail(email)) {
    ElMessage({
      message: t('notEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (!form.password) {
    ElMessage({
      message: t('emptyPwdMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  loginLoading.value = true
  const turnstileToken = loginTurnstileToken
  try {
    const data = await login(email, form.password, turnstileToken)
    await saveToken(data.token)
  } catch (error) {
    if (error?.code === 428) await showLoginTurnstile()
  } finally {
    if (turnstileToken && loginTurnstileId !== null) {
      loginTurnstileToken = ''
      window.turnstile?.reset(loginTurnstileId)
    }
    loginLoading.value = false
  }
}

async function saveToken(token) {
  localStorage.setItem('token', token)
  refreshWebsiteConfig()
  const user = await loginUserInfo();
  accountStore.currentAccountId = user.account.accountId;
  accountStore.currentAccount = user.account;
  userStore.user = user;
  const routers = permsToRouter(user.permKeys);
  routers.forEach(routerData => {
    router.addRoute('layout', routerData);
  });
  await router.replace({name: 'layout'})
  uiStore.showNotice()
  oauthLoading.value = false;
  bindLoading.value = false;
}

function refreshWebsiteConfig() {
  websiteConfig().then(setting => {
    settingStore.settings = setting
    settingStore.domainList = setting.domainList
    if (!suffix.value && setting.domainList.length > 0) {
      suffix.value = setting.domainList[0]
    }
    document.title = setting.title
  }).catch(e => {
    console.error(e)
  })
}


function submitRegister() {

  if (registerLoading.value) return

  if (!registerForm.email) {
    ElMessage({
      message: t('emptyEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  console.log(registerForm.email)

  if (getEmailName(registerForm.email).length < settingStore.settings.minEmailPrefix) {
    ElMessage({
      message: t('minEmailPrefix', {msg: settingStore.settings.minEmailPrefix}),
      type: 'error',
      plain: true,
    })
    return
  }

  const email = getFullEmail(registerForm.email);

  if (!isEmail(email)) {
    ElMessage({
      message: t('notEmailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (!registerForm.password) {
    ElMessage({
      message: t('emptyPwdMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (registerForm.password.length < 6) {
    ElMessage({
      message: t('pwdLengthMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (registerForm.password !== registerForm.confirmPassword) {

    ElMessage({
      message: t('confirmPwdFailMsg'),
      type: 'error',
      plain: true,
    })
    return
  }

  if (settingStore.settings.regKey === 0) {

    if (!registerForm.code) {

      ElMessage({
        message: t('emptyRegKeyMsg'),
        type: 'error',
        plain: true,
      })
      return
    }

  }

  if (!verifyToken && (settingStore.settings.registerVerify === 0 || (settingStore.settings.registerVerify === 2 && settingStore.settings.regVerifyOpen))) {
    if (turnstileRecoveryAttempted) return
    if (!verifyShow.value) {
      verifyShow.value = true
      nextTick(() => {
        if (!turnstileId) {
          try {
            turnstileId = window.turnstile.render('.register-turnstile')
          } catch (e) {
            botJsError.value = true
            console.log('人机验证js加载失败')
            recoverTurnstile()
          }
        } else {
          window.turnstile.reset('.register-turnstile')
        }
      })
    } else if (botJsError.value) {
      recoverTurnstile()
    } else {
      ElMessage({
        message: t('botVerifyMsg'),
        type: "error",
        plain: true
      })
    }
    return;
  }

  const verify = verificationParams()
  if (!verify) return
  registerLoading.value = true

  const form = {
    email,
    password: registerForm.password,
    token: verifyToken,
    code: registerForm.code,
    ...verify
  }

  register(form).then(({regVerifyOpen}) => {
    show.value = 'login'
    registerForm.email = ''
    registerForm.password = ''
    registerForm.confirmPassword = ''
    registerForm.code = ''
    verification.emailChallenge = ''
    verification.emailVerificationCode = ''
    registerLoading.value = false
    verifyToken = ''
    settingStore.settings.regVerifyOpen = regVerifyOpen
    verifyShow.value = false
    ElMessage({
      message: t('regSuccessMsg'),
      type: 'success',
      plain: true,
    })
  }).catch(res => {

    registerLoading.value = false

    if (res.code === 400) {
      verifyToken = ''
      settingStore.settings.regVerifyOpen = true
      if (turnstileId) {
        window.turnstile.reset(turnstileId)
      } else {
        nextTick(() => {
          turnstileId = window.turnstile.render('.register-turnstile')
        })
      }
      verifyShow.value = true

    }
  });
}

</script>


<style>
.el-select-dropdown__item {
  padding: 0 15px;
}

.no-autofill-pwd {
  .el-input__inner {
    -webkit-text-security: disc !important;
  }
}

html.dark .intro-brand img, html.dark .form-brand img { filter: brightness(0) invert(1); }

.neutbo-bind-dialog.el-dialog {
  width: min(440px, calc(100vw - 32px));
  padding: 32px;
  border: 1px solid var(--mail-card-border, #e0e8f3);
  border-radius: 24px;
  box-shadow: 0 22px 64px rgba(36, 63, 102, .2);
}
.neutbo-bind-dialog .el-dialog__header { padding: 0; margin: 0 0 22px; }
.neutbo-bind-dialog .el-dialog__headerbtn { top: 20px; right: 20px; }
.neutbo-dialog-brand { display: flex; align-items: center; gap: 10px; margin-bottom: 24px; color: var(--el-text-color-primary); font-weight: 700; font-size: 15px; }
.neutbo-dialog-brand img { width: 32px; height: 32px; object-fit: contain; }
.neutbo-bind-dialog .el-dialog__title { display: block; color: var(--el-text-color-primary); font-size: 24px; line-height: 1.25; font-weight: 700; letter-spacing: -.03em; margin: 0; }
.neutbo-bind-dialog .bind-container { display: grid; gap: 16px; }
.neutbo-dialog-description { color: var(--el-text-color-secondary); margin: 0; line-height: 1.6; }
.neutbo-bind-dialog .el-input { min-height: 44px; }
.neutbo-bind-dialog .el-input__wrapper { border-radius: 10px; }
.neutbo-bind-dialog .el-input-group__append { border-radius: 0 10px 10px 0; }
.neutbo-bind-dialog .email-input .el-input__wrapper { border-radius: 10px 0 0 10px; }
.neutbo-verified-email { margin: 0; padding: 12px 14px; border: 1px solid #d6e5fa; border-radius: 12px; background: #f3f8ff; color: #58708e; font-size: 13px; line-height: 1.6; overflow-wrap: anywhere; }
.neutbo-verified-email strong { color: #1e3656; font-weight: 600; }
.neutbo-bind-dialog .btn { width: 100%; height: 44px; border-radius: 10px; font-weight: 600; }
html.dark .neutbo-dialog-brand img { filter: brightness(0) invert(1); }
html.dark .neutbo-verified-email { background: #1c2b3d; border-color: #344d68; color: #b2c3d9; }
html.dark .neutbo-verified-email strong { color: #e5efff; }
@media (max-width: 480px) { .neutbo-bind-dialog.el-dialog { padding: 26px 22px; border-radius: 18px; } }
</style>

<style lang="scss" scoped>
#login-box {
  position: relative;
  min-height: 100dvh;
  display: grid;
  place-items: center;
  padding: 24px;
  background: var(--mail-sidebar);
}
.login-background { position: absolute; inset: 0; pointer-events: none; }
.login-card {
  position: relative;
  display: grid;
  grid-template-columns: minmax(0, 36%) minmax(0, 1fr);
  width: min(100%, 720px);
  border: 1px solid var(--mail-card-border);
  border-radius: var(--mail-pane-radius);
  overflow: hidden;
  box-shadow: 0 12px 32px rgb(24 35 57 / 13%);
}
.login-brand {
  padding: 28px;
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 12px;
  background: var(--mail-brand-panel);
  color: #fff;
  font-size: 26px;
  font-weight: 700;
  overflow-wrap: anywhere;
}
.login-brand img {
  width: 52px;
  height: 52px;
  padding: 5px;
  border-radius: var(--mail-control-radius);
  background: #fff;
  object-fit: contain;
  flex-shrink: 0;
}
.container {
  display: flex;
  flex-direction: column;
  justify-content: center;
  min-width: 0;
  padding: 32px;
  background: v-bind(loginOpacity);
}
.form-title { margin: 0 0 16px; font-size: 26px; line-height: 1.25; font-weight: 700; }
.form-desc { margin-bottom: 16px; color: var(--form-desc-color); }
.field-label { display: block; margin-bottom: 6px; font-weight: 600; }
.container .el-input { width: 100%; min-height: 44px; margin-bottom: 14px; }
.container :deep(.el-input__wrapper) { border-radius: var(--mail-control-radius); }
.container .email-input :deep(.el-input__wrapper) { border-radius: var(--mail-control-radius) 0 0 var(--mail-control-radius); }
.container :deep(.el-input__wrapper.is-focus) { box-shadow: 0 0 0 2px var(--mail-accent) inset; }
.container :deep(.el-input__inner:focus-visible) { outline: none; }
.container .btn {
  width: 100%;
  min-height: 44px;
  height: auto;
  padding: 10px 12px;
  border-radius: var(--mail-control-radius);
  font-weight: 600;
}
.container .el-button--primary {
  --el-button-bg-color: var(--mail-action-fill);
  --el-button-border-color: var(--mail-action-fill);
  --el-button-text-color: var(--mail-on-action);
  --el-button-hover-bg-color: var(--mail-action-hover);
  --el-button-hover-border-color: var(--mail-action-hover);
  --el-button-hover-text-color: var(--mail-on-action);
}
.switch { margin-top: 12px; text-align: center; }
.switch button { min-height: 44px; padding: 0 8px; color: var(--mail-accent); font-weight: 600; cursor: pointer; }
.public-info-links { display: flex; justify-content: center; gap: 12px; flex-wrap: wrap; margin-top: 8px; font-size: 13px; }
.public-info-links a { padding: 8px 4px; color: var(--el-text-color-secondary); text-underline-offset: 3px; }
:deep(.el-select-dropdown__item) { padding: 0 10px; }
.bind-container { display: grid; grid-template-columns: 1fr; gap: 15px; }
.setting-icon { position: relative; top: 6px; }
:deep(.el-input-group__append) { padding: 0 4px 0 8px; background: var(--el-bg-color); border-radius: 0 var(--mail-control-radius) var(--mail-control-radius) 0; }
:deep(.el-button+.el-button) { margin: 0; }
.register-turnstile { margin-bottom: 18px; }
.select { position: absolute; right: 30px; width: 100px; opacity: 0; pointer-events: none; visibility: hidden; }
@media (max-width: 640px) {
  #login-box { padding: 16px; }
  .login-card { grid-template-columns: minmax(0, 1fr); max-width: 430px; }
  .login-brand { flex-direction: row; align-items: center; padding: 16px 20px; font-size: 24px; }
  .login-brand img { width: 48px; height: 48px; }
  .container { padding: 24px 20px; }
  .form-title { font-size: 23px; }
}
</style>
