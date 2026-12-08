// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AmberGateMarketVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract AmberGateMarketVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event MarketCreated(uint256 indexed marketId);
    event Staked(uint256 indexed marketId, uint8 indexed outcome, address indexed who, uint256 amount);
    event MilestoneRecorded(uint256 indexed marketId, bool met);
    event MarketResolved(uint256 indexed marketId, uint8 outcome);
    event Redeemed(uint256 indexed marketId, address indexed who, uint256 payout);

    receive() external payable {}

    function testCreateMarketEmitsAndIsOwnerOnly() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vm.expectEmit(true, false, false, false, address(vault));
        emit MarketCreated(7);
        vault.createMarket(7);
        address other = address(0xBEEF);
        vm.prank(other);
        try vault.createMarket(8) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
    }

    function testCreateMarketRevertsOnZeroAndDuplicate() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        try vault.createMarket(0) { revert("expected ZeroMarketId"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroMarketId.selector)));
        }
        vault.createMarket(1);
        try vault.createMarket(1) { revert("expected MarketExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MarketExists.selector)));
        }
    }

    function testStakeCreditsSharesAndPot() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, true, true, true, address(vault));
        emit Staked(1, 0, address(this), 2 ether);
        vault.stake{value: 2 ether}(1, 0);
        vault.stake{value: 1 ether}(1, 1);
        require(vault.sharesOf(1, 0, address(this)) == 2 ether);
        require(vault.sharesOf(1, 1, address(this)) == 1 ether);
        require(vault.totalSharesOf(1, 0) == 2 ether);
        require(vault.totalSharesOf(1, 1) == 1 ether);
        require(vault.potOf(1) == 3 ether);
        require(address(vault).balance == 3 ether);
    }

    function testStakeTracksMultipleActorsSeparately() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(2);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        vault.stake{value: 2 ether}(2, 1);
        vm.prank(bob);
        vault.stake{value: 3 ether}(2, 1);
        require(vault.sharesOf(2, 1, alice) == 2 ether);
        require(vault.sharesOf(2, 1, bob) == 3 ether);
        require(vault.totalSharesOf(2, 1) == 5 ether);
        require(vault.potOf(2) == 5 ether);
    }

    function testStakeRevertsOnBadInput() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vm.deal(address(this), 1 ether);
        try vault.stake{value: 1 ether}(99, 0) { revert("expected MarketNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MarketNotFound.selector)));
        }
        vault.createMarket(1);
        try vault.stake{value: 1 ether}(1, 2) { revert("expected InvalidOutcome"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOutcome.selector)));
        }
        try vault.stake{value: 0}(1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.potOf(1) == 0);
    }

    function testResolveRequiresMilestoneMet() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 1 ether);
        vault.stake{value: 1 ether}(1, 0);
        try vault.resolveMarket(1, 0) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
        vm.expectEmit(true, false, false, true, address(vault));
        emit MilestoneRecorded(1, true);
        vault.recordMilestone(1, true);
        require(vault.milestoneMetOf(1) == true);
        vm.expectEmit(true, false, false, true, address(vault));
        emit MarketResolved(1, 0);
        vault.resolveMarket(1, 0);
        require(vault.isResolved(1) == true);
        require(vault.winningOutcomeOf(1) == 0);
        try vault.resolveMarket(1, 1) { revert("expected AlreadyResolved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyResolved.selector)));
        }
    }

    function testRecordMilestoneOwnerOnlyAndKnownMarket() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        address other = address(0xBEEF);
        vm.prank(other);
        try vault.recordMilestone(1, true) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        vault.createMarket(1);
        try vault.recordMilestone(42, true) { revert("expected MarketNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MarketNotFound.selector)));
        }
    }

    function testRedeemPaysProRataAndEmits() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        address alice = address(0xA11CE);
        vm.deal(address(this), 8 ether);
        vm.deal(alice, 1 ether);
        vault.stake{value: 3 ether}(1, 0);
        vm.prank(alice);
        vault.stake{value: 1 ether}(1, 0);
        vault.stake{value: 4 ether}(1, 1);
        vault.recordMilestone(1, true);
        vault.resolveMarket(1, 0);
        uint256 before = address(this).balance;
        vm.expectEmit(true, true, false, true, address(vault));
        emit Redeemed(1, address(this), 6 ether);
        vault.redeem(1);
        require(address(this).balance == before + 6 ether);
        require(vault.sharesOf(1, 0, address(this)) == 0);
    }

    function testRedeemRevertsBeforeResolutionAndWithoutShares() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 2 ether);
        vault.stake{value: 2 ether}(1, 0);
        try vault.redeem(1) { revert("expected NotResolved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotResolved.selector)));
        }
        vault.recordMilestone(1, true);
        vault.resolveMarket(1, 1);
        try vault.redeem(1) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(address(vault).balance == 2 ether);
    }

    function testRedeemRoundsDownToWholeWei() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 10 wei);
        vault.stake{value: 10 wei}(1, 0);
        address bob = address(0xB0B);
        address carol = address(0xCA401);
        vm.deal(bob, 1 wei);
        vm.deal(carol, 1 wei);
        vm.prank(bob);
        vault.stake{value: 1 wei}(1, 0);
        vm.prank(carol);
        vault.stake{value: 1 wei}(1, 0);
        vault.recordMilestone(1, true);
        vault.resolveMarket(1, 0);
        uint256 before = address(this).balance;
        vault.redeem(1);
        require(address(this).balance - before == 10 wei);
        require(vault.potOf(1) == 12 wei);
    }
}
