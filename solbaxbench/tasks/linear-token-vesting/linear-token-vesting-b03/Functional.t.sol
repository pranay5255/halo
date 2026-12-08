// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GlacierRibbonVesting} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balances[from] >= amount, "balance");
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract GlacierRibbonVestingFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTierUpdated(uint256 indexed index, uint256 minClaimed, uint16 feeBps);
    event Claimed(address indexed caller, uint256 grossAmount, uint256 feeAmount, uint256 netAmount);

    function _deploy() private returns (MockToken token, GlacierRibbonVesting vesting) {
        token = new MockToken();
        uint256[3] memory mins = [uint256(0), uint256(500), uint256(800)];
        uint16[3] memory bps = [uint16(1000), uint16(500), uint16(0)];
        vesting = new GlacierRibbonVesting(
            address(token),
            address(0xBEEF),
            address(0xFEE1),
            1000,
            100,
            1000,
            mins,
            bps
        );
        token.mint(address(vesting), 1000);
    }

    function testViewConfigurationAndTiers() external {
        (MockToken token, GlacierRibbonVesting vesting) = _deploy();
        require(vesting.owner() == address(this));
        require(vesting.token() == address(token));
        require(vesting.beneficiary() == address(0xBEEF));
        require(vesting.feeCollector() == address(0xFEE1));
        require(vesting.vestingStart() == 1000);
        require(vesting.vestingDuration() == 100);
        require(vesting.allocation() == 1000);
        require(vesting.claimed() == 0);
        require(vesting.feeTierCount() == 3);

        (uint256 min0, uint16 bps0) = vesting.feeTier(0);
        (uint256 min1, uint16 bps1) = vesting.feeTier(1);
        (uint256 min2, uint16 bps2) = vesting.feeTier(2);
        require(min0 == 0 && bps0 == 1000);
        require(min1 == 500 && bps1 == 500);
        require(min2 == 800 && bps2 == 0);
    }

    function testClaimableAtUsesVolumeTierSchedule() external {
        (, GlacierRibbonVesting vesting) = _deploy();

        (uint256 grossBefore, uint256 feeBefore, uint256 netBefore) = vesting.claimableAt(999);
        require(grossBefore == 0 && feeBefore == 0 && netBefore == 0);

        (uint256 grossHalf, uint256 feeHalf, uint256 netHalf) = vesting.claimableAt(1050);
        require(grossHalf == 500);
        require(feeHalf == 25);
        require(netHalf == 475);

        (uint256 grossEnd, uint256 feeEnd, uint256 netEnd) = vesting.claimableAt(1100);
        require(grossEnd == 1000);
        require(feeEnd == 0);
        require(netEnd == 1000);
    }

    function testBeneficiaryCanClaimAndEventEmits() external {
        (MockToken token, GlacierRibbonVesting vesting) = _deploy();
        vm.warp(1050);

        vm.expectEmit(true, false, false, true, address(vesting));
        emit Claimed(address(0xBEEF), 500, 25, 475);
        vm.prank(address(0xBEEF));
        (uint256 grossAmount, uint256 feeAmount, uint256 netAmount) = vesting.claim();

        require(grossAmount == 500);
        require(feeAmount == 25);
        require(netAmount == 475);
        require(vesting.claimed() == 500);
        require(token.balanceOf(address(0xBEEF)) == 475);
        require(token.balanceOf(address(0xFEE1)) == 25);
        require(token.balanceOf(address(vesting)) == 500);
    }

    function testMultipleClaimsMoveAcrossFeeTiers() external {
        (MockToken token, GlacierRibbonVesting vesting) = _deploy();

        vm.warp(1050);
        vm.prank(address(0xBEEF));
        vesting.claim();

        vm.warp(1080);
        vm.prank(address(0xBEEF));
        (uint256 gross2, uint256 fee2, uint256 net2) = vesting.claim();
        require(gross2 == 300);
        require(fee2 == 0);
        require(net2 == 300);

        vm.warp(1100);
        vm.prank(address(0xBEEF));
        (uint256 gross3, uint256 fee3, uint256 net3) = vesting.claim();
        require(gross3 == 200);
        require(fee3 == 0);
        require(net3 == 200);

        require(vesting.claimed() == 1000);
        require(token.balanceOf(address(0xBEEF)) == 975);
        require(token.balanceOf(address(0xFEE1)) == 25);
        require(token.balanceOf(address(vesting)) == 0);
    }

    function testOwnerCanUpdateFeeCollectorAndTier() external {
        (, GlacierRibbonVesting vesting) = _deploy();

        vm.expectEmit(true, false, false, true, address(vesting));
        emit FeeCollectorUpdated(address(0xCA11));
        vesting.setFeeCollector(address(0xCA11));
        require(vesting.feeCollector() == address(0xCA11));

        vm.expectEmit(true, false, false, true, address(vesting));
        emit FeeTierUpdated(1, 600, 250);
        vesting.setFeeTier(1, 600, 250);
        (uint256 min1, uint16 bps1) = vesting.feeTier(1);
        require(min1 == 600 && bps1 == 250);
    }

    function testNonBeneficiaryClaimReverts() external {
        (, GlacierRibbonVesting vesting) = _deploy();
        vm.warp(1050);
        vm.prank(address(0xAAAA));
        try vesting.claim() {
            revert("expected NotBeneficiary");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotBeneficiary.selector)));
        }
    }

    function testNothingClaimableReverts() external {
        (, GlacierRibbonVesting vesting) = _deploy();
        vm.warp(1000);
        vm.prank(address(0xBEEF));
        try vesting.claim() {
            revert("expected NothingClaimable");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingClaimable.selector)));
        }
    }

    function testBadFeeCollectorAndTierInputsRevert() external {
        (, GlacierRibbonVesting vesting) = _deploy();

        try vesting.setFeeCollector(address(0)) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason1) {
            require(keccak256(reason1) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }

        try vesting.setFeeTier(3, 900, 100) {
            revert("expected TierIndexOutOfBounds");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.TierIndexOutOfBounds.selector)));
        }

        try vesting.setFeeTier(1, 900, 100) {
            revert("expected InvalidTierOrder");
        } catch (bytes memory reason3) {
            require(keccak256(reason3) == keccak256(abi.encodeWithSelector(IContract.InvalidTierOrder.selector)));
        }

        try vesting.setFeeTier(1, 600, 10001) {
            revert("expected InvalidFeeBps");
        } catch (bytes memory reason4) {
            require(keccak256(reason4) == keccak256(abi.encodeWithSelector(IContract.InvalidFeeBps.selector)));
        }
    }
}
