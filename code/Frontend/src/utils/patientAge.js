// handles is valid date
const isValidDate = (date) => date instanceof Date && !Number.isNaN(date.getTime());

// handles to date only
const toDateOnly = (date) => new Date(date.getFullYear(), date.getMonth(), date.getDate());

// handles parse dob date
export const parseDobDate = (value) => {
  if (value instanceof Date) {
    return isValidDate(value) ? toDateOnly(value) : null;
  }

  const raw = String(value || "").trim();
  if (!raw) return null;

  const isoMatch = raw.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (isoMatch) {
    const year = Number(isoMatch[1]);
    const month = Number(isoMatch[2]);
    const day = Number(isoMatch[3]);
    const parsed = new Date(year, month - 1, day);
    if (
      isValidDate(parsed) &&
      parsed.getFullYear() === year &&
      parsed.getMonth() === month - 1 &&
      parsed.getDate() === day
    ) {
      return toDateOnly(parsed);
    }
    return null;
  }

  const usMatch = raw.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$/);
  if (usMatch) {
    const month = Number(usMatch[1]);
    const day = Number(usMatch[2]);
    const year = Number(usMatch[3]);
    const parsed = new Date(year, month - 1, day);
    if (
      isValidDate(parsed) &&
      parsed.getFullYear() === year &&
      parsed.getMonth() === month - 1 &&
      parsed.getDate() === day
    ) {
      return toDateOnly(parsed);
    }
    return null;
  }

  const fallback = new Date(raw);
  return isValidDate(fallback) ? toDateOnly(fallback) : null;
};

export const getAgeFromDob = (dobValue, asOfValue = new Date()) => {
  const dob = parseDobDate(dobValue);
  if (!dob) return null;

  const asOfRaw = asOfValue instanceof Date ? asOfValue : new Date(asOfValue);
  if (!isValidDate(asOfRaw)) return null;
  const asOf = toDateOnly(asOfRaw);
  if (dob > asOf) return null;

  let age = asOf.getFullYear() - dob.getFullYear();
  const monthDelta = asOf.getMonth() - dob.getMonth();
  const birthdayNotReached = monthDelta < 0 || (monthDelta === 0 && asOf.getDate() < dob.getDate());
  if (birthdayNotReached) {
    age -= 1;
  }
  return age >= 0 ? age : null;
};

// ---------------------------------------------------------------------------
// Patient age and birthday
//
// A script stores the patient's age (patient.age, a number) and birthday
// (patient.birthday, "MM-DD" with no year). The age never changes: a patient
// written as 23 is 23 whenever the script is previewed or downloaded. The birth
// year is worked out at that moment from the age and the birthday.
//
// Scripts saved before this stored a full patient.date_of_birth instead.
// resolvePatientAge converts those, so callers never read date_of_birth directly.
// ---------------------------------------------------------------------------

export const MAX_PATIENT_AGE = 130;

export const BIRTHDAY_MONTHS = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

export const isLeapYear = (year) => (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;

// Days a birthday can fall on in a month. February allows 29 (leap-day birthdays).
export const daysInBirthdayMonth = (month) => [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] || 31;

const pad2 = (n) => String(n).padStart(2, "0");

// Reads an age as a whole number of years, or null when unset or invalid.
export const parseAge = (value) => {
  if (value === null || value === undefined) return null;
  const raw = String(value).trim();
  if (!/^\d{1,3}$/.test(raw)) return null;
  const age = Number(raw);
  return age <= MAX_PATIENT_AGE ? age : null;
};

// Reads "MM-DD" (also "MM/DD", single digits allowed) into { month, day }, or null.
export const parseBirthday = (value) => {
  const match = String(value || "").trim().match(/^(\d{1,2})[-/](\d{1,2})$/);
  if (!match) return null;
  const month = Number(match[1]);
  const day = Number(match[2]);
  if (month < 1 || month > 12 || day < 1 || day > daysInBirthdayMonth(month)) return null;
  return { month, day };
};

// The stored form of a birthday: "MM-DD", or "" when month or day is missing.
export const toBirthdayValue = (month, day) => {
  const parsed = parseBirthday(`${month}-${day}`);
  return parsed ? `${pad2(parsed.month)}-${pad2(parsed.day)}` : "";
};

// A birthday for display: "MM/DD", or "" when unset.
export const formatBirthday = (value) => {
  const parsed = parseBirthday(value);
  return parsed ? `${pad2(parsed.month)}/${pad2(parsed.day)}` : "";
};

// A date for display: "MM/DD/YYYY".
export const formatDateMDY = (date) =>
  isValidDate(date) ? `${pad2(date.getMonth() + 1)}/${pad2(date.getDate())}/${date.getFullYear()}` : "";

// The date of birth that makes the patient exactly `age` on `asOf`.
// A Feb 29 birthday is Feb 28 in years that aren't leap years.
export const dobFromAge = (ageValue, birthdayValue, asOfValue = new Date()) => {
  const age = parseAge(ageValue);
  const birthday = parseBirthday(birthdayValue);
  const asOf = asOfValue instanceof Date ? asOfValue : new Date(asOfValue);
  if (age === null || !birthday || !isValidDate(asOf)) return null;

  const { month, day } = birthday;
  const leapDay = month === 2 && day === 29;
  const asOfYear = asOf.getFullYear();
  const birthdayThisYear = leapDay && !isLeapYear(asOfYear) ? 28 : day;
  const asOfMonth = asOf.getMonth() + 1;
  const reached = asOfMonth > month || (asOfMonth === month && asOf.getDate() >= birthdayThisYear);

  const year = asOfYear - age - (reached ? 0 : 1);
  return new Date(year, month - 1, leapDay && !isLeapYear(year) ? 28 : day);
};

// The patient's age and birthday, whichever way the script stored them.
// For an older script with only date_of_birth, the age is how old the patient was
// on `legacyAsOf` (pass the date the script was saved, when known).
// Returns { age, birthday } (age null and/or birthday "" when unknown) and
// `fromLegacyDob` when the values came from date_of_birth.
export const resolvePatientAge = (patient, legacyAsOf = new Date()) => {
  const p = patient && typeof patient === "object" ? patient : {};
  const age = parseAge(p.age);
  const birthday = parseBirthday(p.birthday) ? toBirthdayValue(...String(p.birthday).split(/[-/]/)) : "";
  if (age !== null || birthday) {
    return { age, birthday, fromLegacyDob: false };
  }

  const dob = parseDobDate(p.date_of_birth || p.dob);
  if (!dob) return { age: null, birthday: "", fromLegacyDob: false };
  return {
    age: getAgeFromDob(dob, legacyAsOf),
    birthday: toBirthdayValue(dob.getMonth() + 1, dob.getDate()),
    fromLegacyDob: true,
  };
};

// The date of birth to print on a script previewed or downloaded on `asOf`, or
// null when the age or birthday is missing.
export const getPatientDob = (patient, asOf = new Date(), legacyAsOf = asOf) => {
  const { age, birthday } = resolvePatientAge(patient, legacyAsOf);
  return dobFromAge(age, birthday, asOf);
};

// The patient's age, or null. Same value everywhere, whenever it is asked.
export const getPatientAge = (patient, legacyAsOf = new Date()) => resolvePatientAge(patient, legacyAsOf).age;

// The date-of-birth line shown on screens and printed on PDFs on `asOf`: "07/02/2003 (age 23)",
// "Age 23" when there is no birthday, or "" when there is no age.
export const formatPatientDobForPrint = (patient, asOf = new Date()) => {
  const age = getPatientAge(patient);
  const dob = getPatientDob(patient, asOf);
  if (dob) return `${formatDateMDY(dob)} (age ${age})`;
  return age === null ? "" : `Age ${age}`;
};

// A list title with the patient's age: "Chest pain, 23".
export const formatTitleWithAge = (titleValue, patient) => {
  const titleText = String(titleValue || "").trim();
  if (!titleText) return "";
  const age = getPatientAge(patient);
  return age === null ? titleText : `${titleText}, ${age}`;
};
