//! Dollar-denominated payments and player balances.

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy)]
pub(crate) struct Income(i32);

impl Income {
    pub(crate) const fn from_dollars(dollars: i32) -> Self {
        Self(dollars)
    }

    pub(crate) fn dollars(self) -> i32 {
        self.0
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub(crate) struct Purse(i32);

impl Purse {
    pub(crate) fn dollars(self) -> i32 {
        self.0
    }

    pub(crate) fn credit(&mut self, income: Income) -> Income {
        let before = self.0;
        self.0 = self.0.saturating_add(income.0);
        Income(self.0 - before)
    }

    pub(crate) fn debit(&mut self, dollars: i32) -> Result<(), &'static str> {
        if dollars < 0 || dollars > self.0 {
            return Err("you do not have enough cash for those purchases.");
        }
        self.0 -= dollars;
        Ok(())
    }
}
