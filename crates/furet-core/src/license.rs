//! Furet Pro: a 14-day trial counted in days of use, then a perpetual license that covers the
//! versions released in the year after its purchase. The UI talks to the store and the seller;
//! the rules live here.

/// Days of use the trial lasts. Days Furet is not opened don't count.
pub const TRIAL_DAYS: u32 = 14;
/// A license covers the versions released within this many seconds of its purchase.
pub const UPDATES_FOR: i64 = 365 * DAY;
/// How old the last check with the seller may get before the next launch checks again.
pub const VALIDATE_AFTER: i64 = 7 * DAY;
const DAY: i64 = 24 * 60 * 60;

/// A license activated on this computer. Times are seconds since the Unix epoch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct License {
  pub key: String,
  /// This computer's activation, which deactivating frees.
  pub activation: String,
  pub purchased: i64,
  /// The last time the seller confirmed the key.
  pub validated: i64,
}

impl License {
  pub fn updates_until(&self) -> i64 {
    self.purchased + UPDATES_FOR
  }

  pub fn needs_validation(&self, now: i64) -> bool {
    now - self.validated >= VALIDATE_AFTER
  }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
  /// The trial never started.
  Free,
  /// `days_left` counts today.
  Trial {
    days_left: u32,
  },
  TrialOver,
  Licensed {
    updates_until: i64,
  },
  /// The license was bought more than a year before this version came out.
  UpdatesExpired {
    updates_until: i64,
  },
}

impl Status {
  pub fn unlocks_pro(self) -> bool {
    matches!(self, Status::Trial { .. } | Status::Licensed { .. })
  }
}

/// `days_used` counts the days of use since the trial started, today included; `released` is
/// this version's release date, unknown in development builds.
pub fn status(license: Option<&License>, days_used: u32, released: Option<i64>) -> Status {
  if let Some(license) = license {
    let updates_until = license.updates_until();
    return match released {
      Some(released) if released > updates_until => Status::UpdatesExpired { updates_until },
      _ => Status::Licensed { updates_until },
    };
  }
  match days_used {
    0 => Status::Free,
    used if used <= TRIAL_DAYS => Status::Trial {
      days_left: TRIAL_DAYS + 1 - used,
    },
    _ => Status::TrialOver,
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  fn license(purchased: i64) -> License {
    License {
      key: "FURET-1".into(),
      activation: "a".into(),
      purchased,
      validated: purchased,
    }
  }

  #[test]
  fn the_trial_counts_days_of_use() {
    assert_eq!(status(None, 0, None), Status::Free);
    assert_eq!(status(None, 1, None), Status::Trial { days_left: 14 });
    assert_eq!(status(None, 14, None), Status::Trial { days_left: 1 });
    assert_eq!(status(None, 15, None), Status::TrialOver);
    assert!(!Status::TrialOver.unlocks_pro());
  }

  #[test]
  fn a_license_covers_a_year_of_releases() {
    let bought = license(1_000 * DAY);
    let until = bought.updates_until();
    assert_eq!(
      status(Some(&bought), 15, None),
      Status::Licensed { updates_until: until }
    );
    assert_eq!(
      status(Some(&bought), 0, Some(until)),
      Status::Licensed { updates_until: until }
    );
    assert_eq!(
      status(Some(&bought), 0, Some(until + DAY)),
      Status::UpdatesExpired { updates_until: until }
    );
    assert!(!status(Some(&bought), 0, Some(until + DAY)).unlocks_pro());
  }

  #[test]
  fn validates_again_after_a_week() {
    let bought = license(0);
    assert!(!bought.needs_validation(6 * DAY));
    assert!(bought.needs_validation(7 * DAY));
  }
}
