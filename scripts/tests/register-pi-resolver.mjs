// Run synced package tests against the same SDK as the tracked Pi extensions.
import { registerHooks } from 'node:module';
import { resolve } from '../../pi/agent/extensions/pi-resolve-hook.mjs';

registerHooks({ resolve });
