import { createRouter, createWebHistory } from 'vue-router';
import store from './store.js';
import { addAuthInvalidListener } from './auth-storage.js';

const LoginPage = () => import('./pages/LoginPage.vue');
const RegisterPage = () => import('./pages/RegisterPage.vue');
const ChatPage = () => import('./pages/ChatPage.vue');
const AdminPage = () => import('./pages/AdminPage.vue');
const AdminUsersPage = () => import('./pages/AdminUsersPage.vue');
const AdminMessagesPage = () => import('./pages/AdminMessagesPage.vue');
const AdminSitePage = () => import('./pages/AdminSitePage.vue');
const AdminRoomPage = () => import('./pages/AdminRoomPage.vue');
const SettingsPage = () => import('./pages/SettingsPage.vue');

const router = createRouter({
  history: createWebHistory(),
  routes: [
    {
      path: '/login',
      name: 'login',
      component: LoginPage,
      meta: { public: true, transition: 'page' }
    },
    {
      path: '/register/:token',
      name: 'register',
      component: RegisterPage,
      meta: { public: true, transition: 'page' }
    },
    {
      // Legacy standalone media page removed: always land on the in-app chat
      // page (CallOverlay handles calls in-place). Never render a standalone
      // media window page.
      path: '/media-call',
      name: 'media-call',
      redirect: { name: 'chat' }
    },
    {
      path: '/',
      name: 'chat',
      component: ChatPage,
      meta: { transition: 'page' }
    },
    {
      path: '/admin',
      component: AdminPage,
      meta: { admin: true, transition: 'page' },
      children: [
        {
          path: '',
          redirect: { name: 'admin-users' }
        },
        {
          path: 'users',
          name: 'admin-users',
          component: AdminUsersPage,
          meta: { admin: true, transition: 'page' }
        },
        {
          path: 'messages',
          name: 'admin-messages',
          component: AdminMessagesPage,
          meta: { admin: true, transition: 'page' }
        },
        {
          path: 'site',
          name: 'admin-site',
          component: AdminSitePage,
          meta: { admin: true, transition: 'page' }
        }
      ]
    },
    {
      path: '/admin/rooms/:kind/:roomId',
      name: 'admin-room',
      component: AdminRoomPage,
      meta: { admin: true, transition: 'page' }
    },
    {
      path: '/settings',
      name: 'settings',
      component: SettingsPage,
      meta: { transition: 'page' }
    },
    {
      // Unknown routes fall back to the chat home (the auth guard then sends
      // signed-out visitors on to /login).
      path: '/:pathMatch(.*)*',
      name: 'not-found',
      redirect: { name: 'chat' }
    }
  ]
});

if (typeof window !== 'undefined') {
  addAuthInvalidListener(() => {
    if (router.currentRoute.value.path !== '/login') {
      void router.push('/login');
    }
  });
}

router.beforeEach(async (to) => {
  if (!store.ready) {
    await store.initialize();
  }

  if (to.meta.allowWithoutAuth) {
    return true;
  }

  if (to.meta.public) {
    if (store.session && to.path === '/login') {
      return '/';
    }
    return true;
  }

  if (!store.session) {
    return {
      name: 'login',
      query: to.fullPath && to.fullPath !== '/' ? { redirect: to.fullPath } : {}
    };
  }

  if (to.meta.admin && !store.session.isAdmin) {
    return '/';
  }

  return true;
});

export default router;
