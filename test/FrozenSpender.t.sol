// SPDX-License-Identifier: MIT

pragma solidity ^0.8.0;

import "openzeppelin-contracts/contracts/proxy/transparent/ProxyAdmin.sol";
import "openzeppelin-contracts/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import "forge-std/Test.sol";
import "../src/StablecoinV3.sol";

/**
 * Tests for audit finding FD-1 (Quantstamp): a frozen spender could still use an
 * existing allowance to move tokens between two unfrozen accounts.
 *
 * In OpenZeppelin 4.8.1, `transferFrom` reduces the allowance through `_approve`,
 * which rejects a frozen spender. An unlimited allowance (type(uint256).max) is
 * never reduced, so `_approve` is not called and the frozen spender was not checked.
 *
 *  F1  A frozen spender cannot move tokens with any allowance, limited or unlimited.
 *  F2  `allowance` reports 0 while the owner or the spender is frozen.
 *  F3  The stored allowance is not changed by freezing and is usable again after unfreezing.
 *  F4  Unfrozen accounts are not affected.
 */
contract FrozenSpenderTest is Test {
    StablecoinV3 internal token;

    address internal owner = address(0xA11CE);
    address internal holder = address(0xB0B);
    address internal spender = address(0x5BE7D);
    address internal recipient = address(0xCAFE);

    uint256 internal constant BALANCE = 1_000e18;

    function setUp() public {
        vm.startPrank(owner);
        Stablecoin v1Impl = new Stablecoin();
        ProxyAdmin proxyAdmin = new ProxyAdmin();
        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(
            address(v1Impl), address(proxyAdmin), abi.encodeWithSignature("initialize(string,string)", "First Digital USD", "FDUSD")
        );
        proxyAdmin.upgradeAndCall(
            proxy, address(new StablecoinV2()), abi.encodeWithSelector(StablecoinV2.initializeV2.selector, "First Digital USD")
        );
        proxyAdmin.upgrade(proxy, address(new StablecoinV3()));
        token = StablecoinV3(address(proxy));
        token.mint(holder, BALANCE);
        vm.stopPrank();
    }

    function _approveAndFreezeSpender(uint256 allowance_) internal {
        vm.prank(holder);
        token.approve(spender, allowance_);
        vm.prank(owner);
        token.freeze(spender);
    }

    // F1: the case reported by the auditor.
    function test_FrozenSpender_UnlimitedAllowance_CannotTransfer() public {
        _approveAndFreezeSpender(type(uint256).max);

        vm.prank(spender);
        vm.expectRevert("ERC20: insufficient allowance");
        token.transferFrom(holder, recipient, 1e18);

        assertEq(token.balanceOf(holder), BALANCE);
        assertEq(token.balanceOf(recipient), 0);
    }

    // F1: a limited allowance was already blocked and stays blocked.
    function test_FrozenSpender_LimitedAllowance_CannotTransfer() public {
        _approveAndFreezeSpender(100e18);

        vm.prank(spender);
        vm.expectRevert("ERC20: insufficient allowance");
        token.transferFrom(holder, recipient, 1e18);
    }

    // F1: fuzzed over allowance and amount.
    function testFuzz_FrozenSpender_CannotTransfer(uint256 allowance_, uint256 amount, bool unlimited) public {
        allowance_ = unlimited ? type(uint256).max : bound(allowance_, 1, type(uint256).max);
        amount = bound(amount, 1, BALANCE);
        _approveAndFreezeSpender(allowance_);

        vm.prank(spender);
        vm.expectRevert();
        token.transferFrom(holder, recipient, amount);

        assertEq(token.balanceOf(holder), BALANCE);
    }

    // F2
    function test_Allowance_IsZeroWhileSpenderFrozen() public {
        _approveAndFreezeSpender(type(uint256).max);
        assertEq(token.allowance(holder, spender), 0);
    }

    // F2
    function test_Allowance_IsZeroWhileOwnerFrozen() public {
        vm.prank(holder);
        token.approve(spender, 100e18);
        vm.prank(owner);
        token.freeze(holder);

        assertEq(token.allowance(holder, spender), 0);
    }

    // F3
    function test_Allowance_RestoredAfterUnfreeze() public {
        _approveAndFreezeSpender(type(uint256).max);

        vm.prank(owner);
        token.unfreeze(spender);
        assertEq(token.allowance(holder, spender), type(uint256).max);

        vm.prank(spender);
        token.transferFrom(holder, recipient, 1e18);
        assertEq(token.balanceOf(recipient), 1e18);
        assertEq(token.allowance(holder, spender), type(uint256).max);
    }

    // F3: a limited allowance keeps its exact remaining value.
    function test_LimitedAllowance_RestoredAfterUnfreeze() public {
        _approveAndFreezeSpender(100e18);

        vm.prank(owner);
        token.unfreeze(spender);

        vm.prank(spender);
        token.transferFrom(holder, recipient, 40e18);
        assertEq(token.allowance(holder, spender), 60e18);
    }

    // F4
    function test_UnfrozenSpender_Unaffected() public {
        vm.prank(holder);
        token.approve(spender, type(uint256).max);
        vm.prank(owner);
        token.freeze(address(0xDEAD)); // an unrelated account

        assertEq(token.allowance(holder, spender), type(uint256).max);
        vm.prank(spender);
        token.transferFrom(holder, recipient, 1e18);
        assertEq(token.balanceOf(recipient), 1e18);
    }
}
