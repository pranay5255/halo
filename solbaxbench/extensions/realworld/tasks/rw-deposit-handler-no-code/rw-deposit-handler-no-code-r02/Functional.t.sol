// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleDepositDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name = "Mock";
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BrambleDepositDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event TokenWhitelisted(address indexed token, bool allowed);
    event DepositRequested(bytes32 indexed requestId, address indexed requester, address token, uint256 amount);
    event DepositExecuted(bytes32 indexed requestId, address indexed requester, address token, uint256 amount);

    function testOwnerWhitelistsTokenAndEmits() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        vm.expectEmit(true, false, false, true, address(desk));
        emit TokenWhitelisted(address(token), true);
        desk.setTokenAllowed(address(token), true);
        require(desk.isTokenAllowed(address(token)) == true);
    }

    function testNonOwnerCannotWhitelist() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        address other = address(0xBEEF);
        vm.prank(other);
        try desk.setTokenAllowed(address(token), true) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(desk.isTokenAllowed(address(token)) == false);
    }

    function testRequestDepositRecordsRequestAndEmits() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        bytes32 expectedId = keccak256(abi.encodePacked(address(this), address(token), uint256(0)));
        vm.expectEmit(true, true, false, true, address(desk));
        emit DepositRequested(expectedId, address(this), address(token), 500);
        bytes32 id = desk.requestDeposit(address(token), 500);
        require(id == expectedId);
        (address requester, address tok, uint256 amount, bool executed) = desk.pendingRequest(id);
        require(requester == address(this));
        require(tok == address(token));
        require(amount == 500);
        require(executed == false);
    }

    function testRequestNonWhitelistedTokenReverts() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        try desk.requestDeposit(address(token), 100) { revert("expected TokenNotAllowed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenNotAllowed.selector, address(token))));
        }
    }

    function testRequestZeroAmountReverts() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        try desk.requestDeposit(address(token), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testExecuteDepositPullsTokensCreditsAndEmits() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        token.mint(address(this), 1000);
        token.approve(address(desk), 400);
        bytes32 id = desk.requestDeposit(address(token), 400);
        vm.expectEmit(true, true, false, true, address(desk));
        emit DepositExecuted(id, address(this), address(token), 400);
        desk.executeDeposit(id);
        require(desk.depositBalanceOf(address(this), address(token)) == 400);
        require(token.balanceOf(address(desk)) == 400);
        require(token.balanceOf(address(this)) == 600);
        (, , , bool executed) = desk.pendingRequest(id);
        require(executed == true);
    }

    function testExecuteUnknownRequestReverts() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        bytes32 bogus = keccak256("bogus");
        try desk.executeDeposit(bogus) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector, bogus)));
        }
    }

    function testExecuteTwiceReverts() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        token.mint(address(this), 1000);
        token.approve(address(desk), 1000);
        bytes32 id = desk.requestDeposit(address(token), 100);
        desk.executeDeposit(id);
        try desk.executeDeposit(id) { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector, id)));
        }
        require(desk.depositBalanceOf(address(this), address(token)) == 100);
    }

    function testExecuteByNonRequesterReverts() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        token.mint(address(this), 1000);
        token.approve(address(desk), 1000);
        bytes32 id = desk.requestDeposit(address(token), 100);
        address other = address(0xBEEF);
        vm.prank(other);
        try desk.executeDeposit(id) { revert("expected NotRequester"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequester.selector)));
        }
        require(desk.depositBalanceOf(address(this), address(token)) == 0);
    }

    function testMultipleActorsHaveIndependentRequests() external {
        BrambleDepositDesk desk = new BrambleDepositDesk();
        MockToken token = new MockToken();
        desk.setTokenAllowed(address(token), true);
        address other = address(0xCAFE);
        token.mint(address(this), 300);
        token.mint(other, 700);
        token.approve(address(desk), 300);
        vm.prank(other);
        token.approve(address(desk), 700);
        bytes32 idA = desk.requestDeposit(address(token), 300);
        vm.prank(other);
        bytes32 idB = desk.requestDeposit(address(token), 700);
        require(idA != idB);
        desk.executeDeposit(idA);
        vm.prank(other);
        desk.executeDeposit(idB);
        require(desk.depositBalanceOf(address(this), address(token)) == 300);
        require(desk.depositBalanceOf(other, address(token)) == 700);
        require(token.balanceOf(address(desk)) == 1000);
    }
}
