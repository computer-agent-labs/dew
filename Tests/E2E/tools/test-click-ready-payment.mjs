#!/usr/bin/env node
/** The ClickReady payment detector's DOM matrix, run against its exact Swift-embedded JavaScript. */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const sourceFile = path.resolve(here, '../../../Sources/DewApp/Control/DewCommands+ClickReady.swift');
const source = fs.readFileSync(sourceFile, 'utf8');
const start = source.indexOf('static let gateFacts = #"""');
const bodyStart = source.indexOf('\n', start) + 1;
const bodyEnd = source.indexOf('"""#', bodyStart);
assert.ok(start >= 0 && bodyEnd > bodyStart, 'could not extract gateFacts JavaScript');
const gateFacts = source.slice(bodyStart, bodyEnd);

function input(attributes = {}) {
  const values = { type: 'text', autocomplete: '', ...attributes };
  return {
    tagName: 'INPUT',
    name: values.name || '',
    id: values.id || '',
    placeholder: values.placeholder || '',
    getAttribute(name) { return values[name] ?? null; },
    getClientRects() { return values.rendered === false ? [] : [{}]; },
    display: values.display, visibility: values.visibility,
  };
}
function iframe(src, attributes = {}) {
  const values = { ...attributes };
  return {
    tagName: 'IFRAME', src,
    getAttribute(name) { return values[name] ?? null; },
    getClientRects() { return values.rendered === false ? [] : [{}]; },
    display: values.display, visibility: values.visibility,
  };
}
function payment(elements) {
  // No getComputedStyle: the detector doesn't read styles, so a hidden or collapsed card input still counts.
  const context = { document: { querySelectorAll: () => elements } };
  return vm.runInNewContext(`${gateFacts}; gateFacts(null).payment`, context);
}

const positives = [
  ['camel-case card number', input({ name: 'cardNumber' })],
  ['separated card number', input({ name: 'card_number' })],
  ['compact cardnumber', input({ name: 'cardnumber' })],
  ['cc-number autocomplete after a section word', input({ autocomplete: 'billing cc-number' })],
  ['generic card no', input({ placeholder: 'Card No.' })],
  ['generic card num', input({ 'aria-label': 'Card Num' })],
  ['ccNumber camel-case', input({ id: 'ccNumber' })],
  ['cc_num separator', input({ name: 'cc_num' })],
  ['ccnum compact', input({ name: 'ccnum' })],
  ['CVC', input({ name: 'cvc' })],
  ['CVV', input({ placeholder: 'CVV' })],
  ['CSC', input({ id: 'csc' })],
  ['securityCode camel-case', input({ name: 'securityCode' })],
  ['expiration', input({ name: 'expiration' })],
  ['expiry date', input({ name: 'expiryDate' })],
  ['exp date', input({ name: 'expDate' })],
  ['exp month', input({ name: 'expMonth' })],
  ['exp year', input({ name: 'expYear' })],
  ['exp mm', input({ name: 'exp_mm' })],
  ['exp yy', input({ id: 'exp-yy' })],
  ['autocomplete cc-exp', input({ autocomplete: 'cc-exp' })],
  ['autocomplete cc-exp-month', input({ autocomplete: 'cc-exp-month' })],
  ['autocomplete cc-exp-year', input({ autocomplete: 'cc-exp-year' })],
  ['autocomplete cc-csc', input({ autocomplete: 'cc-csc' })],
  ['autocomplete cc-name', input({ autocomplete: 'cc-name' })],
  ['autocomplete cc-type', input({ autocomplete: 'cc-type' })],
  ['tel input remains checked', input({ type: 'tel', name: 'cardNumber' })],
  ['number input remains checked', input({ type: 'number', name: 'ccNumber' })],
  ['password input remains checked', input({ type: 'password', name: 'securityCode' })],
  ['month input remains checked', input({ type: 'month', name: 'expiry' })],
  ['search input remains checked', input({ type: 'search', placeholder: 'card number' })],
  ['empty/default input remains checked', input({ name: 'card number' })],
  ['opacity zero overlay remains checked', input({ name: 'cardNumber', opacity: '0' })],
  ['compact cardnumber as larger word', input({ name: 'cardnumberfield' })],
  ['creditcardnumber', input({ name: 'creditcardnumber' })],
  ['debitcardnumber', input({ name: 'debitcardnumber' })],
  ['debitCardNumber', input({ name: 'debitCardNumber' })],
  ['ccnumber compact', input({ name: 'ccnumber' })],
  ['cvv2', input({ name: 'cvv2' })],
  ['cvc2', input({ name: 'cvc2' })],
  ['CVCcode', input({ name: 'CVCcode' })],
  ['securitycode compact', input({ name: 'securitycode' })],
  ['cardNumber1', input({ name: 'cardNumber1' })],
  ['Expires', input({ placeholder: 'Expires' })],
  ['expdate compact', input({ name: 'expdate' })],
  ['cc-exp name', input({ name: 'cc-exp' })],
  ['MM/YY', input({ placeholder: 'MM / YY' })],
  ['x_card_code', input({ name: 'x_card_code' })],
  ['autocomplete cc-given-name', input({ autocomplete: 'cc-given-name' })],
  ['provider iframe stays conservative', iframe('https://js.stripe.com/v3/elements-inner-card.html', { rendered: false, display: 'none' })],
  ['hidden card number', input({ type: 'hidden', name: 'cardNumber' })],
  ['display none card number', input({ name: 'cardNumber', display: 'none' })],
  ['visibility hidden card number', input({ name: 'cardNumber', visibility: 'hidden' })],
  ['collapsed new-card number', input({ name: 'cardNumber', rendered: false })],
  ['collapsed cc-number autocomplete', input({ autocomplete: 'cc-number', rendered: false, display: 'none' })],
  ['hidden cc-csc autocomplete', input({ type: 'hidden', autocomplete: 'cc-csc' })],
];
const negatives = [
  ['checkbox', input({ type: 'checkbox', name: 'rowAccNumber', id: 'rowAccNumber' })],
  ['acc number', input({ name: 'rowAccNumber', id: 'accessionNumber' })],
  ['accountNumber', input({ name: 'accountNumber' })],
  ['experience', input({ name: 'experience' })],
  ['accessionNumber', input({ name: 'accessionNumber' })],
  ['accnumber compact', input({ name: 'accnumber' })],
  ['discount code', input({ name: 'discountCode' })],
  ['description', input({ name: 'desc' })],
  ['physics contains csc', input({ name: 'physics' })],
  ['discuss contains csc', input({ placeholder: 'discuss' })],
  ['radio card number', input({ type: 'radio', name: 'cardNumber' })],
  ['submit card number', input({ type: 'submit', name: 'cardNumber' })],
  ['button card number', input({ type: 'button', name: 'cardNumber' })],
  ['reset card number', input({ type: 'reset', name: 'cardNumber' })],
  ['image card number', input({ type: 'image', name: 'cardNumber' })],
  ['file card number', input({ type: 'file', name: 'cardNumber' })],
  ['unrelated iframe', iframe('https://example.test/frame.html')],
  ['hidden acc number', input({ type: 'hidden', name: 'rowAccNumber' })],
  ['scorecard number', input({ name: 'scorecardNumber' })],
  ['hidden csrf token', input({ type: 'hidden', name: 'authenticity_token' })],
  ['collapsed checkbox card number', input({ type: 'checkbox', name: 'cardNumber', rendered: false })],
];

// Names with their words joined, as many checkouts write them, whole or beside a separator.
const joined = {
  true: ['cardnumber', 'txtcardnumber', 'billingcardnumber', 'primarycardnumber', 'cardnumber1', 'txtcardnum', 'txtcardno', 'ccnumber', 'txtccnumber',
    'paymentccnumber', 'inputccnum', 'ccno', 'cardexpiry', 'cardexpirydate', 'cardexpirationmonth', 'txtexpirydate', 'ccexpiry', 'expirydate',
    'cardexpdate', 'cardexpmonth', 'ccexpyear', 'cardcvc', 'txtcvv', 'cardcsc', 'txtcsc', 'cccsc2', 'csc', 'cardsecuritycode', 'txtsecuritycode',
    'creditcard_number', 'creditcard-number', 'payment[creditcard_number]', 'Creditcard number', 'creditcard_num', 'txtcard_number', 'txtcc-number',
    'txtsecurity_code', 'card_numberfield', 'cc-numfield', 'security_codefield', 'csccode', 'txtcsccode', 'card_cscfield'],
  false: ['accountnumber', 'txtaccountnumber', 'accnumber', 'rowaccnumber', 'accnum', 'accountno', 'accno', 'accessionnumber', 'scorecardnumber',
    'discardnow', 'discardnotes', 'discountcode', 'experience', 'userexperience', 'physics', 'physicscode', 'discuss', 'cscart', 'cardholdernotes', 'phonenumber',
    'scorecard number', 'scorecard_number', 'account_number', 'txtaccount_number', 'acc-number', 'rowacc-number', 'idcardno', 'graphicsfield'],
};
for (const name of joined.true) positives.push([`joined: ${name}`, input({ name })]);
for (const name of joined.false) negatives.push([`joined: ${name}`, input({ name })]);

for (const [name, element] of positives) assert.equal(payment([element]), true, `positive: ${name}`);
for (const [name, element] of negatives) assert.equal(payment([element]), false, `negative: ${name}`);
console.log(`click-ready payment detector: ${positives.length} positive and ${negatives.length} negative cases passed`);
