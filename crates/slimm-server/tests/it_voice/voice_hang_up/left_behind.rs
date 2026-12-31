// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hanging up on the device a call was just taken over from.

use super::World;

/// Joining on the phone and hanging up the computer a moment later: the phone keeps the call.
#[tokio::test]
async fn a_hang_up_on_the_device_left_behind_does_not_end_the_call_that_moved() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    let (_, minted) = world.asks(&world.lounge, &phone, "").await;
    world.hangs_up(&world.lounge, &computer).await;

    world.sfu_lets_in(&world.lounge, &minted, "PA_2").await;

    world.is_left_in(&world.lounge).await;
    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}

/// Leave pressed on the computer just after the phone took the call: the phone's next blip must
/// not cost it the call, and its own hang-up still ends it.
#[tokio::test]
async fn a_hang_up_on_the_device_left_behind_does_not_stop_the_comeback_of_the_other() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.lounge, &phone).await;
    world.hangs_up(&world.lounge, &computer).await;

    world.comes_back(&world.lounge, &phone).await;
    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;

    world.hangs_up(&world.lounge, &phone).await;
    world
        .stays_out(&world.lounge, &phone, "?automatic=true")
        .await;
}

/// The call came back to the device it was taken from, so that one's hang-up counts again.
#[tokio::test]
async fn a_device_that_took_the_call_back_hangs_up_for_good() {
    let world = World::start().await;
    let (computer, phone) = (world.computer(), world.phone.clone());
    world.joins(&world.lounge, &computer).await;
    world.joins(&world.lounge, &phone).await;
    world.joins(&world.lounge, &computer).await;
    world.hangs_up(&world.lounge, &computer).await;

    world
        .stays_out(&world.lounge, &computer, "?automatic=true")
        .await;
}
