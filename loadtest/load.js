import http from 'k6/http';
import { check } from 'k6';

const TARGET = __ENV.TARGET;
if (!TARGET) {
  throw new Error('Set the target: k6 run -e TARGET=<prod-public-ip> loadtest/load.js');
}

export const options = {
  stages: [
    { duration: '2m', target: 200 },  // ramp up to 200 parallel users
    { duration: '20m', target: 200 }, // hold: the scale-out alarm needs sustained load
    { duration: '1m', target: 0 },    // ramp down
  ],
};

export default function () {
  const res = http.get(`http://${TARGET}/`);
  check(res, { 'status is 200': (r) => r.status === 200 });
}
