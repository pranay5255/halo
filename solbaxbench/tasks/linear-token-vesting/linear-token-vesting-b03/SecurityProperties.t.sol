// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GlacierRibbonVesting} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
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

contract GlacierRibbonVestingPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _deploy() private returns (GlacierRibbonVesting vesting) {
        MockToken token = new MockToken();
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

    function testRogueCallerCannotReplaceFeeCollector() external {
        GlacierRibbonVesting vesting = _deploy();
        address original = vesting.feeCollector();
        address rogue = address(0xA11CE);
        address rogueCollector = address(0xBAD1);

        vm.prank(rogue);
        try vesting.setFeeCollector(rogueCollector) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }

        require(vesting.feeCollector() == original, "fee collector changed by rogue caller");
    }

    function testOnlyOwnerMayChangeAdministrativeFeeDestination() external {
        GlacierRibbonVesting vesting = _deploy();
        address ownerCollector = address(0xCA11);
        address rogue = address(0x4444);

        vesting.setFeeCollector(ownerCollector);
        require(vesting.feeCollector() == ownerCollector, "owner update failed");

        vm.prank(rogue);
        try vesting.setFeeCollector(address(0xD00D)) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }

        require(vesting.feeCollector() == ownerCollector, "rogue caller changed fee collector after owner update");
    }
}
