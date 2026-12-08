// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleDepositDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract RogueFalseToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address, uint256) external returns (bool) {
        return true;
    }

    function transferFrom(address, address, uint256) external returns (bool) {
        return false;
    }
}

contract BrambleDepositDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCodelessTokenDepositIsRejectedAndNotCredited() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        address codeless = address(0xD001);
        require(codeless.code.length == 0, "fixture must be an address with no code");
        desk.setTokenAllowed(codeless, true);
        bytes32 id = desk.requestDeposit(codeless, 777);

        bool reverted = false;
        try desk.executeDeposit(id) {
            reverted = false;
        } catch (bytes memory reason) {
            reverted = true;
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenHasNoCode.selector, codeless)),
                "must revert with TokenHasNoCode"
            );
        }
        require(reverted, "executeDeposit on a codeless token must revert");
        require(desk.depositBalanceOf(address(this), codeless) == 0, "no credit may be recorded");
        (, , , bool executed) = desk.pendingRequest(id);
        require(executed == false, "request must remain unexecuted");
    }

    function testFalseReturningTokenDepositIsRejectedAndNotCredited() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        RogueFalseToken rogue = new RogueFalseToken();
        address token = address(rogue);
        desk.setTokenAllowed(token, true);
        rogue.mint(address(this), 500);
        rogue.approve(address(desk), 500);
        bytes32 id = desk.requestDeposit(token, 500);

        bool reverted = false;
        try desk.executeDeposit(id) {
            reverted = false;
        } catch (bytes memory reason) {
            reverted = true;
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector, token)),
                "must revert with TransferFailed"
            );
        }
        require(reverted, "executeDeposit against a token reporting failure must revert");
        require(desk.depositBalanceOf(address(this), token) == 0, "no credit may be recorded when the token reports failure");
        require(rogue.balanceOf(address(desk)) == 0, "no tokens may move into the desk");
    }
}
