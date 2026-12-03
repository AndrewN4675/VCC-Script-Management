import { describe, expect, it } from "vitest";
import {
  dobFromAge,
  formatBirthday,
  formatDateMDY,
  formatPatientDobForPrint,
  getAgeFromDob,
  getPatientAge,
  getPatientDob,
  parseAge,
  parseBirthday,
  resolvePatientAge,
  toBirthdayValue,
} from "./patientAge";

const day = (y, m, d) => new Date(y, m - 1, d);

describe("dobFromAge", () => {
  it("keeps the patient the same age whatever year the script is downloaded", () => {
    for (const year of [2022, 2026, 2028, 2100]) {
      const asOf = day(year, 9, 1);
      const dob = dobFromAge(23, "03-15", asOf);
      expect(getAgeFromDob(dob, asOf)).toBe(23);
      expect(formatDateMDY(dob)).toBe(`03/15/${year - 23}`);
    }
  });

  it("goes back a year when the birthday hasn't come yet", () => {
    expect(formatDateMDY(dobFromAge(23, "12-25", day(2026, 12, 3)))).toBe("12/25/2002");
    expect(formatDateMDY(dobFromAge(23, "12-03", day(2026, 12, 3)))).toBe("12/03/2003");
  });

  it("handles a newborn", () => {
    expect(formatDateMDY(dobFromAge(0, "11-20", day(2026, 12, 3)))).toBe("11/20/2026");
  });

  it("uses Feb 28 for a leap-day birthday in years that aren't leap years", () => {
    expect(formatDateMDY(dobFromAge(23, "02-29", day(2026, 12, 3)))).toBe("02/28/2003");
    expect(formatDateMDY(dobFromAge(22, "02-29", day(2026, 12, 3)))).toBe("02/29/2004");
  });

  it("counts a leap-day birthday as reached on Feb 28 of a non-leap year", () => {
    expect(formatDateMDY(dobFromAge(23, "02-29", day(2027, 2, 28)))).toBe("02/29/2004");
    expect(formatDateMDY(dobFromAge(23, "02-29", day(2027, 2, 27)))).toBe("02/28/2003");
    // In a leap year the birthday is Feb 29 itself.
    expect(formatDateMDY(dobFromAge(23, "02-29", day(2028, 2, 28)))).toBe("02/29/2004");
  });

  it("returns null without an age or birthday", () => {
    expect(dobFromAge(null, "03-15")).toBeNull();
    expect(dobFromAge(23, "")).toBeNull();
  });
});

describe("parsing", () => {
  it("reads ages", () => {
    expect(parseAge(23)).toBe(23);
    expect(parseAge("0")).toBe(0);
    expect(parseAge("")).toBeNull();
    expect(parseAge("23.5")).toBeNull();
    expect(parseAge(-1)).toBeNull();
    expect(parseAge(500)).toBeNull();
  });

  it("reads birthdays", () => {
    expect(parseBirthday("03-15")).toEqual({ month: 3, day: 15 });
    expect(parseBirthday("3/5")).toEqual({ month: 3, day: 5 });
    expect(parseBirthday("02-29")).toEqual({ month: 2, day: 29 });
    expect(parseBirthday("02-30")).toBeNull();
    expect(parseBirthday("13-01")).toBeNull();
    expect(toBirthdayValue(3, 5)).toBe("03-05");
    expect(toBirthdayValue(3, "")).toBe("");
    expect(formatBirthday("03-05")).toBe("03/05");
  });
});

describe("resolvePatientAge", () => {
  it("uses the stored age and birthday", () => {
    expect(resolvePatientAge({ age: 23, birthday: "3-5" })).toEqual({
      age: 23,
      birthday: "03-05",
      fromLegacyDob: false,
    });
  });

  it("prefers age and birthday over an old date_of_birth", () => {
    const patient = { age: 40, birthday: "01-01", date_of_birth: "1991-07-02" };
    expect(getPatientAge(patient, day(2026, 12, 3))).toBe(40);
  });

  it("converts an old date_of_birth using the date the script was saved", () => {
    const patient = { date_of_birth: "1991-07-02" };
    expect(resolvePatientAge(patient, day(2026, 10, 28))).toEqual({
      age: 35,
      birthday: "07-02",
      fromLegacyDob: true,
    });
    // Saved in 2026 at 35, downloaded in 2030: still 35.
    const dob = getPatientDob(patient, day(2030, 1, 1), day(2026, 10, 28));
    expect(formatDateMDY(dob)).toBe("07/02/1994");
  });

  it("returns nothing for a patient with no age data", () => {
    expect(resolvePatientAge({})).toEqual({ age: null, birthday: "", fromLegacyDob: false });
    expect(formatPatientDobForPrint({})).toBe("");
  });

  it("shows the full date of birth for the day it is shown", () => {
    const patient = { age: 23, birthday: "07-02" };
    expect(formatPatientDobForPrint(patient, day(2026, 12, 3))).toBe("07/02/2003 (age 23)");
    expect(formatPatientDobForPrint(patient, day(2100, 1, 1))).toBe("07/02/2076 (age 23)");
    expect(formatPatientDobForPrint({ age: 23 }, day(2026, 12, 3))).toBe("Age 23");
  });
});
