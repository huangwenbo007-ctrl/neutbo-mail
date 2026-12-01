import http from '@/axios/index.js';

export function login(email, password, turnstileToken) {
    return http.post('/login', {email, password, turnstileToken})
}

export function logout() {
    return http.delete('/logout')
}

export function register(form) {
    return http.post('/register', form)
}

export function sendRegistrationCode(externalEmail) {
    return http.post('/register/email-code', {externalEmail})
}
