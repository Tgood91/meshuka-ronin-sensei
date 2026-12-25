// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {SenseiCoordinator} from "../src/SenseiCoordinator.sol";

contract SenseiCoordinatorTest is Test {
    SenseiCoordinator sensei;
    address meshuka = address(0xBEEF);
    address provider = address(0xA11CE);

    function setUp() public {
        sensei = new SenseiCoordinator(meshuka);
    }

    function test_rolesStaySeparate() public view {
        assertEq(sensei.meshukaEvaluator(), meshuka);
        assertEq(sensei.SWAPS_ENABLED(), false);
        assertEq(sensei.BROADCAST_ENABLED(), false);
        assertEq(sensei.BASE_SWAP_SIZE_CENTS(), 10);
        assertEq(sensei.EPOCHS_PER_DAY(), 6);
    }

    function test_requestSubmitAndClose() public {
        bytes32 record = keccak256("epoch-1-base");
        uint256 id = sensei.requestEpochReview(1, 8453, record);
        SenseiCoordinator.Review memory review = sensei.getReview(id);
        assertEq(uint256(review.status), uint256(SenseiCoordinator.ReviewStatus.Requested));
        assertEq(review.evaluator, meshuka);
        assertEq(review.chainId, 8453);

        vm.prank(provider);
        sensei.submitEpochRecord(id, keccak256("epoch-1-base-submitted"));
        review = sensei.getReview(id);
        assertEq(uint256(review.status), uint256(SenseiCoordinator.ReviewStatus.Submitted));

        sensei.closeReview(id);
        review = sensei.getReview(id);
        assertEq(uint256(review.status), uint256(SenseiCoordinator.ReviewStatus.Closed));
    }

    function test_acceptsMonadAndBnb() public {
        sensei.requestEpochReview(6, 143, keccak256("monad"));
        sensei.requestEpochReview(2, 56, keccak256("bnb"));
    }

    function test_rejectsBadEpochChainAndEmptyRecord() public {
        vm.expectRevert(SenseiCoordinator.BadEpoch.selector);
        sensei.requestEpochReview(0, 8453, keccak256("x"));
        vm.expectRevert(SenseiCoordinator.BadEpoch.selector);
        sensei.requestEpochReview(7, 8453, keccak256("x"));
        vm.expectRevert(SenseiCoordinator.BadChain.selector);
        sensei.requestEpochReview(1, 1, keccak256("x"));
        vm.expectRevert(SenseiCoordinator.EmptyRecord.selector);
        sensei.requestEpochReview(1, 8453, bytes32(0));
    }

    function test_cannotCloseBeforeSubmit() public {
        uint256 id = sensei.requestEpochReview(1, 8453, keccak256("x"));
        vm.expectRevert(SenseiCoordinator.BadStatus.selector);
        sensei.closeReview(id);
    }

    function test_onlyOwnerClosesAndSetsEvaluator() public {
        uint256 id = sensei.requestEpochReview(1, 8453, keccak256("x"));
        sensei.submitEpochRecord(id, keccak256("y"));
        vm.prank(provider);
        vm.expectRevert(SenseiCoordinator.NotOwner.selector);
        sensei.closeReview(id);

        vm.prank(provider);
        vm.expectRevert(SenseiCoordinator.NotOwner.selector);
        sensei.setMeshukaEvaluator(address(0x1234));
    }

    function test_unsetEvaluatorBlocksRequests() public {
        SenseiCoordinator blank = new SenseiCoordinator(address(0));
        vm.expectRevert(SenseiCoordinator.EvaluatorUnset.selector);
        blank.requestEpochReview(1, 8453, keccak256("x"));
    }
}
